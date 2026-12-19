-- =====================================================================
-- Brote: si ese día ninguno de los dos tiene una comida aprobada, nadie suma puntos.
-- Antes cada uno le daba 1 punto al otro (y se anulaban). Ahora el punto solo va
-- para quien sí cumplió.
-- Se puede correr las veces que quieras: reemplaza la función, no borra nada.
-- =====================================================================

create or replace function public.srv_close_day(p_date date)
returns table (couple_id uuid, failed_user uuid, failed_name text, beneficiary uuid, beneficiary_name text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
begin
  -- 0) Las notas que nadie revisó, se aprueban solas.
  perform private.close_exams(p_date);

  -- 1) Lo que nadie revisó, se aprueba solo.
  update public.meals m
     set review = 'ok', review_auto = true, reviewed_at = now()
   where m.local_date = p_date and m.review is null;

  -- 2) Quien no tiene ninguna comida aprobada ese día le da 1 punto a su pareja,
  --    solo si la pareja sí cumplió (si fallan los dos, nadie suma). Una sola vez por día.
  return query
  with full_couples as (
    select pr.couple_id from public.profiles pr
     where pr.couple_id is not null
     group by pr.couple_id having count(*) = 2
  ),
  pairs as (
    select me.id as failed, o.id as partner, me.couple_id
      from public.profiles me
      join public.profiles o on o.couple_id = me.couple_id and o.id <> me.id
     where me.couple_id in (select fc.couple_id from full_couples fc)
       and p_date > (greatest(me.joined_at, o.joined_at) at time zone private.app_tz())::date
       and not exists (
         select 1 from public.meals ml
          where ml.user_id = me.id and ml.local_date = p_date and ml.review = 'ok')
       and exists (
         select 1 from public.meals ml
          where ml.user_id = o.id and ml.local_date = p_date and ml.review = 'ok')
  ),
  ins as (
    insert into public.point_events (couple_id, user_id, amount, kind, source_user_id, ref_date, note)
    select pairs.couple_id, pairs.partner, 1, 'miss', pairs.failed, p_date, 'Día sin fruta ni verdura'
      from pairs
    on conflict (source_user_id, ref_date) where kind = 'miss' do nothing
    returning point_events.couple_id, point_events.user_id, point_events.source_user_id
  )
  select ins.couple_id, ins.source_user_id, f.name, ins.user_id, b.name
    from ins
    join public.profiles f on f.id = ins.source_user_id
    join public.profiles b on b.id = ins.user_id;
end $$;
revoke execute on function public.srv_close_day from public, anon, authenticated;
grant execute on function public.srv_close_day to service_role;
