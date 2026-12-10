-- Módulo Guardia · etapa 1: registro de SALIDA de camiones + alimentación del odómetro.
-- Correr en Supabase → SQL Editor. Crear los guardias con rol 'Guardia' y ciudad 'GUARDIA'
-- (ciudad que no coincide con ningún vehículo: ninguna política por ciudad le da acceso extra).

create table if not exists public.guardia_salidas (
  id          bigint generated always as identity primary key,
  fecha       date not null,
  hora        time,
  patente     text not null,
  conductor   text,
  destinos    text[] not null default '{}',          -- hasta 3 (columnas Destino de la planilla)
  odometro    int,                                    -- km digitado por el guardia
  odo_estado  text not null default 'Sin lectura'
              check (odo_estado in ('Aplicado','Por revisar','Corregido','Sin aplicar','Sin lectura')),
  odo_anterior int,                                   -- km que tenía el vehículo al registrar
  odo_final   int,                                    -- km vigente tras aplicar/corregir
  odo_motivo  text,
  odo_resuelto_por text,
  odo_resuelto_en  timestamptz,
  petroleo    text,
  carro       text,
  sello_camion text,
  sello_carro  text,
  candados    text[] not null default '{}',          -- hasta 4 (COD/CANDADO)
  usuario     text,
  user_id     uuid default auth.uid(),
  creado_en   timestamptz not null default now()
);
create index if not exists guardia_salidas_fecha_idx on public.guardia_salidas (fecha desc);

alter table public.guardia_salidas enable row level security;
create policy guardia_salidas_sel on public.guardia_salidas for select to authenticated
  using (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
-- Sin políticas de insert/update/delete: solo escriben los RPC de abajo.

-- Registrar una salida. Devuelve el estado del odómetro:
--  Aplicado    km >= actual → actualiza vehiculos.odometro
--  Por revisar km <  actual → se guarda la salida, el vehículo NO cambia
--  Sin aplicar patente fuera de la flota / fuera de alcance del Guardia
--  Sin lectura no se digitó odómetro
create or replace function public.guardia_registrar_salida(
  p_fecha date, p_hora time, p_patente text, p_conductor text, p_destinos text[],
  p_odometro int, p_petroleo text, p_carro text, p_sello_camion text, p_sello_carro text,
  p_candados text[])
returns text language plpgsql security definer set search_path = public as $$
declare
  rol text := coalesce(get_mi_rol(), '');
  n   text := regexp_replace(upper(coalesce(p_patente,'')), '[^A-Z0-9]', '', 'g');
  v   public.vehiculos%rowtype; u text;
  est text := 'Sin lectura'; ant int; fin int; pat text;
begin
  if rol not in ('Guardia','Administrador','Gestor') then raise exception 'Sin permiso para registrar salidas'; end if;
  if n = '' then raise exception 'Ingresa la patente'; end if;
  if p_fecha is null then raise exception 'Ingresa la fecha'; end if;
  if p_odometro is not null and (p_odometro < 0 or p_odometro > 3000000) then raise exception 'Odómetro fuera de rango'; end if;

  pat := upper(trim(p_patente));
  select * into v from vehiculos where regexp_replace(upper(patente), '[^A-Z0-9]', '', 'g') = n for update;
  if found then
    pat := v.patente; ant := v.odometro;
    if p_odometro is not null then
      if rol = 'Guardia' and (upper(coalesce(v.ciudad,'')) not in ('SANTIAGO','OPERACIONES') or v.estado = 'Inactivo') then
        est := 'Sin aplicar';
      elsif p_odometro >= coalesce(v.odometro, 0) then
        est := 'Aplicado'; fin := p_odometro;
        update vehiculos set odometro = p_odometro where id = v.id;
      else
        est := 'Por revisar';
      end if;
    end if;
  elsif p_odometro is not null then
    est := 'Sin aplicar';
  end if;

  select nombre into u from perfiles where email = auth.jwt() ->> 'email';
  insert into guardia_salidas (fecha, hora, patente, conductor, destinos, odometro, odo_estado, odo_anterior, odo_final,
                               petroleo, carro, sello_camion, sello_carro, candados, usuario)
  values (p_fecha, p_hora, pat, nullif(trim(p_conductor),''), coalesce(p_destinos,'{}'), p_odometro, est, ant, fin,
          nullif(trim(p_petroleo),''), nullif(trim(p_carro),''), nullif(trim(p_sello_camion),''),
          nullif(trim(p_sello_carro),''), coalesce(p_candados,'{}'), u);
  return est;
end $$;

-- Corregir / resolver el odómetro de un registro (solo Administrador y Gestor).
-- Devuelve true si también actualizó el vehículo; false si ya existe una lectura posterior
-- (en ese caso solo se corrige el registro, para no pisar un km más nuevo).
create or replace function public.guardia_resolver_odometro(p_id bigint, p_km int, p_motivo text)
returns boolean language plpgsql security definer set search_path = public as $$
declare r public.guardia_salidas%rowtype; v public.vehiculos%rowtype; u text; ok boolean := false; hay boolean;
begin
  if coalesce(get_mi_rol(), '') not in ('Administrador','Gestor') then
    raise exception 'Solo Administrador o Gestor pueden corregir el odómetro';
  end if;
  if p_km is null or p_km < 0 or p_km > 3000000 then raise exception 'Odómetro fuera de rango'; end if;
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la corrección'; end if;
  select * into r from guardia_salidas where id = p_id for update;
  if not found then raise exception 'El registro no existe'; end if;

  select * into v from vehiculos
   where regexp_replace(upper(patente), '[^A-Z0-9]', '', 'g') = regexp_replace(upper(r.patente), '[^A-Z0-9]', '', 'g') for update;
  hay := found;
  if hay and not exists (select 1 from guardia_salidas s
                          where s.id > r.id and s.patente = r.patente and s.odo_estado in ('Aplicado','Corregido')) then
    update vehiculos set odometro = p_km where id = v.id;
    ok := true;
  end if;

  select nombre into u from perfiles where email = auth.jwt() ->> 'email';
  update guardia_salidas
     set odo_estado = 'Corregido', odo_final = p_km, odo_motivo = trim(p_motivo),
         odo_resuelto_por = u, odo_resuelto_en = now()
   where id = p_id;
  return ok;
end $$;

revoke execute on function public.guardia_registrar_salida(date,time,text,text,text[],int,text,text,text,text,text[]) from public, anon;
revoke execute on function public.guardia_resolver_odometro(bigint,int,text) from public, anon;
grant  execute on function public.guardia_registrar_salida(date,time,text,text,text[],int,text,text,text,text,text[]) to authenticated;
grant  execute on function public.guardia_resolver_odometro(bigint,int,text) to authenticated;

-- El Guardia nunca escribe directo en vehiculos (las políticas restrictivas se combinan con AND)
create policy guardia_no_ins on public.vehiculos as restrictive for insert to authenticated
  with check (get_mi_rol() is distinct from 'Guardia');
create policy guardia_no_upd on public.vehiculos as restrictive for update to authenticated
  using (get_mi_rol() is distinct from 'Guardia');
create policy guardia_no_del on public.vehiculos as restrictive for delete to authenticated
  using (get_mi_rol() is distinct from 'Guardia');
