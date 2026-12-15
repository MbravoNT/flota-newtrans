-- Módulo Guardia · etapa 2c: AUDITORÍA DE RUTA (seguimiento de paradas de los camiones troncales).
-- Nace de una SALIDA (guardia_salidas) pero puede cambiar patente/conductor (p. ej. cambio de camión en ruta).
-- Correr en Supabase → SQL Editor (idempotente). Requiere guardia_salidas.sql.

create table if not exists public.guardia_auditoria (
  id         bigint generated always as identity primary key,
  salida_id  bigint references public.guardia_salidas(id) on delete set null,
  fecha      date not null,               -- fecha de la salida (igual a la de la salida vinculada)
  patente    text not null,
  conductor  text,
  destino    text,                        -- código de destino final (CCP, LSQ…)
  hr_salida  time,                        -- Hr salida CDD
  hr_des_tac time,                        -- He Des. Tac: hora de desactivación de la teclera al salir
  usuario    text,
  user_id    uuid default auth.uid(),
  creado_en  timestamptz not null default now()
);
create unique index if not exists guardia_auditoria_salida_uq on public.guardia_auditoria (salida_id) where salida_id is not null;
create index if not exists guardia_auditoria_fecha_idx on public.guardia_auditoria (fecha desc);

create table if not exists public.guardia_auditoria_paradas (
  id           bigint generated always as identity primary key,
  auditoria_id bigint not null references public.guardia_auditoria(id) on delete cascade,
  nro          smallint not null,         -- 1ra, 2da, 3ra…
  hr_detencion time,
  bloqueado    text,                      -- 'SE MANTIENE' o vacío
  lugar        text,
  hr_hab_tec   time,                      -- hora de habilitación de la teclera
  hr_desh_tec  time,                      -- hora de deshabilitación de la teclera
  motivo       text,
  unique (auditoria_id, nro)
);

alter table public.guardia_auditoria enable row level security;
alter table public.guardia_auditoria_paradas enable row level security;
drop policy if exists guardia_auditoria_sel on public.guardia_auditoria;
drop policy if exists guardia_auditoria_del on public.guardia_auditoria;
drop policy if exists guardia_auditoria_paradas_sel on public.guardia_auditoria_paradas;
create policy guardia_auditoria_sel on public.guardia_auditoria for select to authenticated
  using (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
create policy guardia_auditoria_del on public.guardia_auditoria for delete to authenticated
  using (coalesce(get_mi_rol(),'') in ('Administrador','Gestor'));
create policy guardia_auditoria_paradas_sel on public.guardia_auditoria_paradas for select to authenticated
  using (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
-- Sin políticas de insert/update: solo escribe el RPC.

-- Crear (p_id null) o editar una auditoría. p_paradas: [{hr_detencion,bloqueado,lugar,hr_hab_tec,hr_desh_tec,motivo}, …]
-- Reemplaza las paradas completas; las vacías se descartan. Si viene p_salida_id, la fecha es la de esa salida.
create or replace function public.guardia_guardar_auditoria(
  p_id bigint, p_salida_id bigint, p_fecha date, p_patente text, p_conductor text, p_destino text,
  p_hr_salida time, p_hr_des_tac time, p_paradas jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  rol text := coalesce(get_mi_rol(), ''); u text; rid bigint := p_id; pat text := upper(trim(coalesce(p_patente,'')));
  n int := 0; x jsonb; s public.guardia_salidas%rowtype; ps jsonb := coalesce(p_paradas, '[]'::jsonb);
begin
  if rol not in ('Guardia','Administrador','Gestor') then raise exception 'Sin permiso'; end if;
  if pat = '' then raise exception 'Ingresa la patente'; end if;
  if jsonb_typeof(ps) <> 'array' or jsonb_array_length(ps) > 8 then raise exception 'Paradas inválidas'; end if;
  if p_salida_id is not null then
    select * into s from guardia_salidas where id = p_salida_id;
    if not found then raise exception 'La salida no existe'; end if;
    p_fecha := s.fecha;
  end if;
  if p_fecha is null then raise exception 'Ingresa la fecha'; end if;
  select nombre into u from perfiles where email = auth.jwt() ->> 'email';

  if p_id is null then
    insert into guardia_auditoria (salida_id, fecha, patente, conductor, destino, hr_salida, hr_des_tac, usuario)
    values (p_salida_id, p_fecha, pat, nullif(trim(p_conductor),''), nullif(trim(p_destino),''), p_hr_salida, p_hr_des_tac, u)
    returning id into rid;
  else
    update guardia_auditoria set salida_id = p_salida_id, fecha = p_fecha, patente = pat, conductor = nullif(trim(p_conductor),''),
        destino = nullif(trim(p_destino),''), hr_salida = p_hr_salida, hr_des_tac = p_hr_des_tac
     where id = p_id;
    if not found then raise exception 'La auditoría no existe'; end if;
    delete from guardia_auditoria_paradas where auditoria_id = p_id;
  end if;

  for x in select * from jsonb_array_elements(ps) loop
    if coalesce(nullif(x->>'hr_detencion',''), nullif(trim(x->>'bloqueado'),''), nullif(trim(x->>'lugar'),''),
                nullif(x->>'hr_hab_tec',''), nullif(x->>'hr_desh_tec',''), nullif(trim(x->>'motivo'),'')) is null then continue; end if;
    n := n + 1;
    insert into guardia_auditoria_paradas (auditoria_id, nro, hr_detencion, bloqueado, lugar, hr_hab_tec, hr_desh_tec, motivo)
    values (rid, n, nullif(x->>'hr_detencion','')::time, nullif(trim(x->>'bloqueado'),''), nullif(trim(x->>'lugar'),''),
            nullif(x->>'hr_hab_tec','')::time, nullif(x->>'hr_desh_tec','')::time, nullif(trim(x->>'motivo'),''));
  end loop;
  return rid;
exception when unique_violation then
  raise exception 'Esa salida ya tiene una auditoría';
end $$;

revoke execute on function public.guardia_guardar_auditoria(bigint,bigint,date,text,text,text,time,time,jsonb) from public, anon;
grant  execute on function public.guardia_guardar_auditoria(bigint,bigint,date,text,text,text,time,time,jsonb) to authenticated;

notify pgrst, 'reload schema';
