-- Room codes: random() is predictable, gen_random_uuid() uses the server's strong random source.
create or replace function private.generate_session_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  alphabet constant text := '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
  candidate text;
begin
  for i in 1..20 loop
    candidate := '';
    for j in 1..6 loop
      candidate := candidate || substr(
        alphabet,
        1 + (('x' || left(gen_random_uuid()::text, 8))::bit(32)::bigint % length(alphabet))::integer,
        1
      );
    end loop;
    if not exists (select 1 from public.sessions where public_code = candidate) then
      return candidate;
    end if;
  end loop;
  raise exception 'Não foi possível gerar um código único';
end;
$$;

-- A session that is deleted or past its expiry accepts no more games, votes or draws.
create or replace function private.is_session_live(target_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.sessions s
    where s.id = target_session_id
      and s.deleted_at is null
      and (s.expires_at is null or s.expires_at > now())
      and private.is_session_member(s.id)
  );
$$;
revoke all on function private.is_session_live(uuid) from public, anon;
grant execute on function private.is_session_live(uuid) to authenticated;

-- Members write session_games directly, so the table itself has to refuse unsafe values.
-- Links the app never could display are cleared first; otherwise the checks would block later updates.
update public.session_games
set image_url = null
where image_url is not null
  and (image_url !~ '^https://shared\.akamai\.steamstatic\.com/' or char_length(image_url) > 2048);
update public.session_games
set store_url = null
where store_url is not null
  and (store_url !~* '^https?://[^[:space:]]+$' or char_length(store_url) > 2048);
update public.session_games
set tags = tags[1:30], features = features[1:30], platforms = platforms[1:10]
where cardinality(tags) > 30 or cardinality(features) > 30 or cardinality(platforms) > 10;
update public.session_games set tags = '{}' where char_length(array_to_string(tags, ',')) > 4000;
update public.session_games set features = '{}' where char_length(array_to_string(features, ',')) > 4000;
update public.session_games set platforms = '{}' where char_length(array_to_string(platforms, ',')) > 1000;
update public.session_games set normalized_name = left(normalized_name, 320) where char_length(normalized_name) > 320;

alter table public.session_games
  add constraint session_games_image_url_host check (
    image_url is null
    or (image_url ~ '^https://shared\.akamai\.steamstatic\.com/' and char_length(image_url) <= 2048)
  ),
  add constraint session_games_store_url_scheme check (
    store_url is null
    or (store_url ~* '^https?://[^[:space:]]+$' and char_length(store_url) <= 2048)
  ),
  add constraint session_games_list_sizes check (
    cardinality(tags) <= 30 and cardinality(features) <= 30 and cardinality(platforms) <= 10
  ),
  add constraint session_games_text_sizes check (
    char_length(normalized_name) <= 320
    and char_length(array_to_string(tags, ',')) <= 4000
    and char_length(array_to_string(features, ',')) <= 4000
    and char_length(array_to_string(platforms, ',')) <= 1000
  );

-- Clients may add games but not choose ids, timestamps or the removed state, and never edit rows:
-- removal and session changes go through the audited RPCs.
revoke insert, update on public.session_games from authenticated;
grant insert (
  session_id, catalog_game_id, steam_appid, source, name, normalized_name, image_url, store_url,
  platforms, features, min_players, max_players, notes, description, tags, game_mode, added_by
) on public.session_games to authenticated;
drop policy session_games_update_admin on public.session_games;
revoke update on public.sessions from authenticated;
drop policy sessions_update_owner on public.sessions;

drop policy session_games_insert_member on public.session_games;
create policy session_games_insert_member
on public.session_games for insert to authenticated
with check (
  added_by = (select auth.uid())
  and private.can_perform_session_action(session_games.session_id, 'add_game')
  and private.is_session_live(session_games.session_id)
  and exists (
    select 1 from public.sessions s
    where s.id = session_games.session_id and s.status = 'open'
  )
);

-- Ownership rows must point at a game of the same session, for a current member.
drop policy ownership_insert_own on public.game_ownership;
create policy ownership_insert_own
on public.game_ownership for insert to authenticated
with check (
  user_id = (select auth.uid())
  and private.is_session_live(game_ownership.session_id)
  and exists (
    select 1 from public.session_games sg
    where sg.id = game_ownership.session_game_id and sg.session_id = game_ownership.session_id
  )
);
drop policy ownership_update_own on public.game_ownership;
create policy ownership_update_own
on public.game_ownership for update to authenticated
using (user_id = (select auth.uid()))
with check (
  user_id = (select auth.uid())
  and private.is_session_live(game_ownership.session_id)
  and exists (
    select 1 from public.session_games sg
    where sg.id = game_ownership.session_game_id and sg.session_id = game_ownership.session_id
  )
);

create or replace function private.enforce_vote_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_method public.decision_method;
  current_status public.session_status;
  is_locked boolean;
  allow_changes boolean;
  max_votes smallint;
  existing_vote_count integer;
begin
  -- One vote at a time per member; otherwise parallel requests all count before any is stored.
  perform pg_advisory_xact_lock(hashtextextended(new.session_id::text || new.user_id::text, 0));

  select s.decision_method, s.status, ss.voting_locked, ss.allow_vote_changes, ss.max_votes_per_member
  into current_method, current_status, is_locked, allow_changes, max_votes
  from public.sessions s
  join public.session_settings ss on ss.session_id = s.id
  where s.id = new.session_id
    and s.deleted_at is null
    and (s.expires_at is null or s.expires_at > now());

  if current_status is null or current_status not in ('open', 'deciding') or is_locked then
    raise exception 'A votação está fechada';
  end if;
  if not exists (
    select 1
    from public.session_games
    where id = new.session_game_id
      and session_id = new.session_id
      and removed_at is null
  ) then
    raise exception 'Jogo inválido';
  end if;
  if tg_op = 'UPDATE' and not allow_changes then
    raise exception 'A alteração de voto está desativada';
  end if;

  if tg_op = 'UPDATE' then
    select count(*) into existing_vote_count
    from public.votes v
    where v.session_id = new.session_id
      and v.user_id = new.user_id
      and v.id <> old.id;
  else
    select count(*) into existing_vote_count
    from public.votes v
    where v.session_id = new.session_id
      and v.user_id = new.user_id;
  end if;

  if max_votes > 0 and existing_vote_count >= max_votes then
    raise exception 'Limite de votos atingido';
  end if;

  if current_method = 'single_vote' then
    if not allow_changes and existing_vote_count > 0 then
      raise exception 'A alteração de voto está desativada';
    end if;
    delete from public.votes
    where session_id = new.session_id
      and user_id = new.user_id
      and session_game_id <> new.session_game_id;
  end if;
  return new;
end;
$$;

-- The result type needs an explicit cast; without it every draw failed.
create or replace function public.draw_session_game(
  target_session_id uuid,
  weighted boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  selected_game uuid;
  run_id uuid;
  selected_method public.decision_method;
  vote_snapshot jsonb;
begin
  if uid is null
    or not private.can_perform_session_action(target_session_id, 'start_decision') then
    raise exception 'Sem permissão para iniciar a decisão';
  end if;
  select decision_method into selected_method
  from public.sessions
  where id = target_session_id
    and status in ('open', 'deciding')
    and deleted_at is null
    and (expires_at is null or expires_at > now());
  if selected_method is null then raise exception 'Sessão não está aberta'; end if;

  select coalesce(jsonb_object_agg(game_id, vote_count), '{}'::jsonb)
  into vote_snapshot
  from (
    select sg.id game_id, count(v.id) vote_count
    from public.session_games sg
    left join public.votes v on v.session_game_id = sg.id
    where sg.session_id = target_session_id and sg.removed_at is null
    group by sg.id
  ) counts;

  if weighted then
    select sg.id into selected_game
    from public.session_games sg
    left join public.votes v on v.session_game_id = sg.id
    where sg.session_id = target_session_id and sg.removed_at is null
    group by sg.id
    order by -ln(greatest(random(), 0.000001)) / greatest(count(v.id), 1)
    limit 1;
  else
    select sg.id into selected_game
    from public.session_games sg
    where sg.session_id = target_session_id and sg.removed_at is null
    order by random()
    limit 1;
  end if;
  if selected_game is null then raise exception 'Nenhum jogo elegível'; end if;

  insert into public.decision_runs(session_id, method, initiated_by, seed, snapshot, completed_at)
  values (
    target_session_id,
    (case when weighted then 'weighted_random' else 'random' end)::public.decision_method,
    uid,
    gen_random_uuid()::text,
    vote_snapshot,
    now()
  )
  returning id into run_id;
  insert into public.decision_results(session_id, decision_run_id, session_game_id)
  values (target_session_id, run_id, selected_game);
  insert into public.audit_logs(session_id, actor_id, action, entity_type, entity_id, metadata)
  values (
    target_session_id,
    uid,
    'decision.drawn',
    'session_game',
    selected_game,
    jsonb_build_object('weighted', weighted)
  );
  return jsonb_build_object('game_id', selected_game, 'run_id', run_id);
end;
$$;
