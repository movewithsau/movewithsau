-- =====================================================================
-- MOVE · Notas del coach en varios días + memoria de cues
-- Lo corre Sau en Supabase > SQL Editor, completo y de una vez.
--
-- SOLO ADITIVO: crea tablas nuevas. No lee ni modifica programas, notas,
-- registros, fotos ni peso, así que no necesita respaldo previo.
-- RLS queda desactivado, como en el resto del proyecto. No se agregan policies.
-- Se puede correr dos veces: la segunda no cambia nada.
-- No incluye carga de notas viejas.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- N1 · Historial de cada lote de notas (para deshacer)
--      items = por destino: ejercicio, semana, día, nota antes y después.
--      El tipo de client_id se toma del tipo real de clients.id.
-- ---------------------------------------------------------------------
do $do$
declare t text;
begin
  select format_type(a.atttypid, a.atttypmod) into t
  from pg_attribute a
  where a.attrelid = 'public.clients'::regclass and a.attname = 'id' and not a.attisdropped;
  if t is null then
    raise exception 'No encontré clients.id: avisale a Claude antes de seguir';
  end if;

  execute format($f$
    create table if not exists public.program_note_edits (
      id            uuid primary key default gen_random_uuid(),
      client_id     %s not null references public.clients(id) on delete cascade,
      exercise_key  text not null,
      exercise_name text not null,
      note_added    text not null,
      items         jsonb not null,
      created_at    timestamptz not null default now(),
      reverted_at   timestamptz null
    )$f$, t);
end
$do$;

create index if not exists program_note_edits_client_idx
  on public.program_note_edits (client_id, created_at desc);

alter table public.program_note_edits disable row level security;
-- Desde 2026 Supabase no da acceso a las tablas nuevas por sí solo. Sin delete: la app no borra.
grant select, insert, update on public.program_note_edits to anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- N2 · Memoria de cues (solo la usa la vista del coach)
--      Un texto por ejercicio: repetirlo actualiza cliente y fecha.
--      "Quitar" solo llena hidden_at. text_hash evita que una nota larga
--      rompa el índice único.
-- ---------------------------------------------------------------------
do $do$
declare t text;
begin
  select format_type(a.atttypid, a.atttypmod) into t
  from pg_attribute a
  where a.attrelid = 'public.clients'::regclass and a.attname = 'id' and not a.attisdropped;

  execute format($f$
    create table if not exists public.coach_exercise_cues (
      id            uuid primary key default gen_random_uuid(),
      exercise_key  text not null,
      cue_text      text not null,
      text_key      text not null,
      text_hash     text generated always as (md5(text_key)) stored,
      client_id     %s null references public.clients(id) on delete set null,
      last_used_at  timestamptz null,
      created_at    timestamptz not null default now(),
      hidden_at     timestamptz null,
      unique (exercise_key, text_hash)
    )$f$, t);
end
$do$;

alter table public.coach_exercise_cues disable row level security;
grant select, insert, update on public.coach_exercise_cues to anon, authenticated, service_role;

commit;

-- ---------------------------------------------------------------------
-- VERIFICACIÓN (solo lectura). Esperado, por cada tabla:
--   rls_activado = false · policies = 0 · app_puede_usarla = true · app_puede_borrar = false
-- ("app_puede_borrar" en true solo indica que tu proyecto da ese permiso por defecto.)
-- ---------------------------------------------------------------------
select c.relname as tabla,
       c.relrowsecurity as rls_activado,
       (select count(*) from pg_policy p where p.polrelid = c.oid) as policies,
       has_table_privilege('anon', c.oid, 'select')
         and has_table_privilege('anon', c.oid, 'insert')
         and has_table_privilege('anon', c.oid, 'update') as app_puede_usarla,
       has_table_privilege('anon', c.oid, 'delete') as app_puede_borrar,
       (select string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ', ' order by a.attnum)
          from pg_attribute a where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped) as columnas
from pg_class c
where c.relnamespace = 'public'::regnamespace
  and c.relname in ('program_note_edits', 'coach_exercise_cues')
order by 1;

-- ---------------------------------------------------------------------
-- ROLLBACK (borra SOLO las tablas nuevas y su historial; las notas ya
-- agregadas a los ejercicios quedan como están)
-- drop table if exists public.coach_exercise_cues;
-- drop table if exists public.program_note_edits;
-- ---------------------------------------------------------------------
