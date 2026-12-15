-- Módulo Guardia · etapa 2a: planillas SANTIAGO y AEROPUERTO (salidas y llegadas de reparto local).
-- Correr en Supabase → SQL Editor (idempotente). No toca el odómetro: estas planillas no traen km.

create table if not exists public.guardia_reparto (
  id             bigint generated always as identity primary key,
  origen         text not null check (origen in ('Santiago','Aeropuerto')),
  fecha          date not null,
  patente        text not null,
  chofer         text,
  peoneta        text,                 -- solo Santiago
  hora_salida    time,
  pallets_salida text,                 -- texto libre: '6', '2+4C', '6C' (solo Santiago)
  hora_llegada   time,                 -- null = el móvil aún no vuelve
  pallets_llegada text,                -- solo Santiago
  destinos       text,                 -- solo Santiago: comunas separadas por coma
  candado        text,                 -- solo Aeropuerto (COD/CANDADO)
  usuario        text,
  user_id        uuid default auth.uid(),
  creado_en      timestamptz not null default now()
);
create index if not exists guardia_reparto_fecha_idx on public.guardia_reparto (fecha desc);

alter table public.guardia_reparto enable row level security;

drop policy if exists guardia_reparto_sel on public.guardia_reparto;
drop policy if exists guardia_reparto_ins on public.guardia_reparto;
drop policy if exists guardia_reparto_upd on public.guardia_reparto;
drop policy if exists guardia_reparto_del on public.guardia_reparto;
create policy guardia_reparto_sel on public.guardia_reparto for select to authenticated
  using (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
create policy guardia_reparto_ins on public.guardia_reparto for insert to authenticated
  with check (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
create policy guardia_reparto_upd on public.guardia_reparto for update to authenticated
  using (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'))
  with check (coalesce(get_mi_rol(),'') in ('Guardia','Administrador','Gestor'));
create policy guardia_reparto_del on public.guardia_reparto for delete to authenticated
  using (coalesce(get_mi_rol(),'') in ('Administrador','Gestor'));

notify pgrst, 'reload schema';
