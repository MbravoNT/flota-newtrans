-- Módulo Guardia · etapa 2b: odómetro en Santiago y Aeropuerto (km al salir y al llegar).
-- Mismo criterio que Salida: km >= actual → 'Aplicado' (actualiza vehiculos.odometro) · km < actual → 'Por revisar'
-- (el vehículo no cambia) · patente fuera de Santiago/Operaciones o inactiva → 'Sin aplicar'.
-- Correr en Supabase → SQL Editor (idempotente). Requiere guardia_reparto.sql y guardia_salidas.sql.

alter table public.guardia_reparto
  add column if not exists odo_salida int,
  add column if not exists odo_salida_estado text not null default 'Sin lectura',
  add column if not exists odo_llegada int,
  add column if not exists odo_llegada_estado text not null default 'Sin lectura',
  add column if not exists odo_anterior int,        -- km que tenía el vehículo antes de la primera lectura
  add column if not exists odo_motivo text,
  add column if not exists odo_resuelto_por text,
  add column if not exists odo_resuelto_en timestamptz;

do $$ begin
  alter table public.guardia_reparto add constraint guardia_reparto_odo_s_chk
    check (odo_salida_estado in ('Aplicado','Por revisar','Corregido','Sin aplicar','Sin lectura'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.guardia_reparto add constraint guardia_reparto_odo_l_chk
    check (odo_llegada_estado in ('Aplicado','Por revisar','Corregido','Sin aplicar','Sin lectura'));
exception when duplicate_object then null; end $$;

-- Interna: aplica una lectura al vehículo según la regla anterior. No es llamable desde la web.
create or replace function public._guardia_aplicar_odo(p_rol text, p_patente text, p_km int, out est text, out ant int, out pat text)
language plpgsql security definer set search_path = public as $$
declare n text := regexp_replace(upper(coalesce(p_patente,'')), '[^A-Z0-9]', '', 'g'); v public.vehiculos%rowtype;
begin
  est := 'Sin lectura'; pat := upper(trim(p_patente));
  select * into v from vehiculos where regexp_replace(upper(patente), '[^A-Z0-9]', '', 'g') = n for update;
  if found then
    pat := v.patente; ant := v.odometro;
    if p_km is not null then
      if p_rol = 'Guardia' and (upper(coalesce(v.ciudad,'')) not in ('SANTIAGO','OPERACIONES') or v.estado = 'Inactivo') then
        est := 'Sin aplicar';
      elsif p_km >= coalesce(v.odometro, 0) then
        est := 'Aplicado'; update vehiculos set odometro = p_km where id = v.id;
      else
        est := 'Por revisar';
      end if;
    end if;
  elsif p_km is not null then
    est := 'Sin aplicar';
  end if;
end $$;
revoke execute on function public._guardia_aplicar_odo(text,text,int) from public, anon, authenticated;

-- Crear (p_id null) o editar un registro. Solo aplica al vehículo las lecturas nuevas o modificadas.
create or replace function public.guardia_guardar_reparto(
  p_id bigint, p_origen text, p_fecha date, p_patente text, p_chofer text, p_peoneta text,
  p_hora_salida time, p_pallets_salida text, p_hora_llegada time, p_pallets_llegada text,
  p_destinos text, p_candado text, p_odo_salida int, p_odo_llegada int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  rol text := coalesce(get_mi_rol(), ''); u text; r public.guardia_reparto%rowtype; a record;
  es text := 'Sin lectura'; el text := 'Sin lectura'; ant int; pat text := upper(trim(coalesce(p_patente,''))); oS int; oL int; rid bigint := p_id;
begin
  if rol not in ('Guardia','Administrador','Gestor') then raise exception 'Sin permiso'; end if;
  if p_origen not in ('Santiago','Aeropuerto') then raise exception 'Origen inválido'; end if;
  if p_fecha is null or pat = '' then raise exception 'Ingresa fecha y patente'; end if;
  if (p_odo_salida is not null and (p_odo_salida < 0 or p_odo_salida > 3000000))
     or (p_odo_llegada is not null and (p_odo_llegada < 0 or p_odo_llegada > 3000000)) then raise exception 'Odómetro fuera de rango'; end if;
  select nombre into u from perfiles where email = auth.jwt() ->> 'email';

  if p_id is not null then
    select * into r from guardia_reparto where id = p_id for update;
    if not found then raise exception 'El registro no existe'; end if;
    es := r.odo_salida_estado; el := r.odo_llegada_estado; ant := r.odo_anterior; oS := r.odo_salida; oL := r.odo_llegada;
  end if;

  if p_odo_salida is not null and p_odo_salida is distinct from oS then
    select * into a from _guardia_aplicar_odo(rol, pat, p_odo_salida);
    es := a.est; ant := coalesce(ant, a.ant); pat := a.pat; oS := p_odo_salida;
  end if;
  if p_odo_llegada is not null and p_odo_llegada is distinct from oL then
    select * into a from _guardia_aplicar_odo(rol, pat, p_odo_llegada);
    el := a.est; ant := coalesce(ant, a.ant); pat := a.pat; oL := p_odo_llegada;
  end if;

  if p_id is null then
    insert into guardia_reparto (origen, fecha, patente, chofer, peoneta, hora_salida, pallets_salida, hora_llegada, pallets_llegada,
        destinos, candado, odo_salida, odo_salida_estado, odo_llegada, odo_llegada_estado, odo_anterior, usuario)
    values (p_origen, p_fecha, pat, nullif(trim(p_chofer),''), nullif(trim(p_peoneta),''), p_hora_salida, nullif(trim(p_pallets_salida),''),
        p_hora_llegada, nullif(trim(p_pallets_llegada),''), nullif(trim(p_destinos),''), nullif(trim(p_candado),''),
        oS, es, oL, el, ant, u)
    returning id into rid;
  else
    update guardia_reparto set origen = p_origen, fecha = p_fecha, patente = pat, chofer = nullif(trim(p_chofer),''),
        peoneta = nullif(trim(p_peoneta),''), hora_salida = p_hora_salida, pallets_salida = nullif(trim(p_pallets_salida),''),
        hora_llegada = p_hora_llegada, pallets_llegada = nullif(trim(p_pallets_llegada),''), destinos = nullif(trim(p_destinos),''),
        candado = nullif(trim(p_candado),''), odo_salida = oS, odo_salida_estado = es, odo_llegada = oL, odo_llegada_estado = el,
        odo_anterior = ant
     where id = p_id;
  end if;
  return jsonb_build_object('id', rid, 'salida', es, 'llegada', el);
end $$;

-- Corregir una lectura (p_cual = 'salida' | 'llegada'). Solo Administrador y Gestor.
-- true = también actualizó el vehículo; false = ya hay una lectura posterior y solo se corrige el registro.
create or replace function public.guardia_resolver_odometro_reparto(p_id bigint, p_cual text, p_km int, p_motivo text)
returns boolean language plpgsql security definer set search_path = public as $$
declare r public.guardia_reparto%rowtype; v public.vehiculos%rowtype; u text; ok boolean := false; hay boolean; n text;
begin
  if coalesce(get_mi_rol(), '') not in ('Administrador','Gestor') then raise exception 'Solo Administrador o Gestor pueden corregir el odómetro'; end if;
  if p_cual not in ('salida','llegada') then raise exception 'Lectura inválida'; end if;
  if p_km is null or p_km < 0 or p_km > 3000000 then raise exception 'Odómetro fuera de rango'; end if;
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la corrección'; end if;
  select * into r from guardia_reparto where id = p_id for update;
  if not found then raise exception 'El registro no existe'; end if;
  n := regexp_replace(upper(r.patente), '[^A-Z0-9]', '', 'g');

  select * into v from vehiculos where regexp_replace(upper(patente), '[^A-Z0-9]', '', 'g') = n for update;
  hay := found;
  if hay
     and not (p_cual = 'salida' and r.odo_llegada_estado in ('Aplicado','Corregido'))
     and not exists (select 1 from guardia_reparto s where s.id > r.id and regexp_replace(upper(s.patente), '[^A-Z0-9]', '', 'g') = n
                        and (s.odo_salida_estado in ('Aplicado','Corregido') or s.odo_llegada_estado in ('Aplicado','Corregido')))
     and not exists (select 1 from guardia_salidas t where regexp_replace(upper(t.patente), '[^A-Z0-9]', '', 'g') = n
                        and t.creado_en > r.creado_en and t.odo_estado in ('Aplicado','Corregido')) then
    update vehiculos set odometro = p_km where id = v.id;
    ok := true;
  end if;

  select nombre into u from perfiles where email = auth.jwt() ->> 'email';
  update guardia_reparto set
      odo_salida         = case when p_cual = 'salida'  then p_km else odo_salida end,
      odo_salida_estado  = case when p_cual = 'salida'  then 'Corregido' else odo_salida_estado end,
      odo_llegada        = case when p_cual = 'llegada' then p_km else odo_llegada end,
      odo_llegada_estado = case when p_cual = 'llegada' then 'Corregido' else odo_llegada_estado end,
      odo_motivo = trim(p_motivo), odo_resuelto_por = u, odo_resuelto_en = now()
   where id = p_id;
  return ok;
end $$;

revoke execute on function public.guardia_guardar_reparto(bigint,text,date,text,text,text,time,text,time,text,text,text,int,int) from public, anon;
revoke execute on function public.guardia_resolver_odometro_reparto(bigint,text,int,text) from public, anon;
grant  execute on function public.guardia_guardar_reparto(bigint,text,date,text,text,text,time,text,time,text,text,text,int,int) to authenticated;
grant  execute on function public.guardia_resolver_odometro_reparto(bigint,text,int,text) to authenticated;

-- Desde ahora se escribe solo por los RPC (así nadie falsea el estado del odómetro). Borrar sigue siendo Administrador/Gestor.
drop policy if exists guardia_reparto_ins on public.guardia_reparto;
drop policy if exists guardia_reparto_upd on public.guardia_reparto;

notify pgrst, 'reload schema';
