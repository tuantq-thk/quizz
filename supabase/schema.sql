-- Team Quiz Arena — Supabase schema
-- Chạy toàn bộ file này một lần trong Supabase SQL Editor.

create extension if not exists pgcrypto;

create table if not exists public.quiz_sets (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text not null default '',
  questions jsonb not null check (jsonb_typeof(questions) = 'array' and jsonb_array_length(questions) > 0),
  is_public boolean not null default true,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create table if not exists public.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z0-9]{6}$'),
  host_id uuid not null references auth.users(id),
  quiz_set_id uuid not null references public.quiz_sets(id),
  quiz_snapshot jsonb not null,
  phase text not null default 'lobby' check (phase in ('lobby','question','reveal','finished')),
  question_index integer not null default 0,
  phase_ends_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.participants (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 24),
  score integer not null default 0 check (score >= 0),
  correct_count integer not null default 0 check (correct_count >= 0),
  joined_at timestamptz not null default now(),
  unique(room_id, user_id)
);

create table if not exists public.answers (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  question_index integer not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  selected_index integer not null check (selected_index between 0 and 3),
  is_correct boolean not null,
  response_ms integer not null check (response_ms >= 0),
  awarded_points integer not null check (awarded_points >= 0),
  answered_at timestamptz not null default now(),
  unique(room_id, question_index, user_id)
);

alter table public.quiz_sets enable row level security;
alter table public.rooms enable row level security;
alter table public.participants enable row level security;
alter table public.answers enable row level security;

create or replace function public.is_room_member(p_room_id uuid)
returns boolean language sql stable security definer set search_path = public
as $$ select exists(select 1 from participants where room_id=p_room_id and user_id=auth.uid()) $$;

drop policy if exists "read public quiz sets" on public.quiz_sets;
create policy "read public quiz sets" on public.quiz_sets for select to authenticated using (is_public or created_by=auth.uid());
drop policy if exists "members read room" on public.rooms;
create policy "members read room" on public.rooms for select to authenticated using (public.is_room_member(id));
drop policy if exists "members read leaderboard" on public.participants;
create policy "members read leaderboard" on public.participants for select to authenticated using (public.is_room_member(room_id));
drop policy if exists "read own answers" on public.answers;
create policy "read own answers" on public.answers for select to authenticated using (user_id=auth.uid());

create or replace function public.generate_room_code()
returns text language plpgsql volatile security definer set search_path = public
as $$
declare result text;
begin
  loop
    -- Không phụ thuộc vị trí schema của pgcrypto trên từng Supabase project.
    result := upper(substr(md5(random()::text || clock_timestamp()::text),1,6));
    exit when not exists(select 1 from rooms where code=result);
  end loop;
  return result;
end $$;

create or replace function public.create_room(p_host_name text)
returns text language plpgsql security definer set search_path = public
as $$
declare v_set quiz_sets%rowtype; v_room rooms%rowtype;
begin
  if auth.uid() is null then raise exception 'Bạn chưa có phiên đăng nhập'; end if;
  if char_length(trim(p_host_name)) not between 1 and 24 then raise exception 'Tên phải có 1–24 ký tự'; end if;
  select * into v_set from quiz_sets where is_public order by created_at limit 1;
  if v_set.id is null then raise exception 'Chưa có bộ câu hỏi công khai'; end if;
  insert into rooms(code,host_id,quiz_set_id,quiz_snapshot) values(generate_room_code(),auth.uid(),v_set.id,v_set.questions) returning * into v_room;
  insert into participants(room_id,user_id,name) values(v_room.id,auth.uid(),trim(p_host_name));
  return v_room.code;
end $$;

create or replace function public.join_room(p_code text,p_name text)
returns uuid language plpgsql security definer set search_path = public
as $$
declare v_room rooms%rowtype; v_id uuid;
begin
  if auth.uid() is null then raise exception 'Bạn chưa có phiên đăng nhập'; end if;
  if char_length(trim(p_name)) not between 1 and 24 then raise exception 'Tên phải có 1–24 ký tự'; end if;
  select * into v_room from rooms where code=upper(trim(p_code));
  if v_room.id is null then raise exception 'Không tìm thấy phòng'; end if;
  if v_room.phase <> 'lobby' and not exists(select 1 from participants where room_id=v_room.id and user_id=auth.uid()) then raise exception 'Phiên đã bắt đầu'; end if;
  insert into participants(room_id,user_id,name) values(v_room.id,auth.uid(),trim(p_name))
    on conflict(room_id,user_id) do update set name=excluded.name returning id into v_id;
  return v_id;
end $$;

create or replace function public.start_room(p_code text)
returns void language plpgsql security definer set search_path = public
as $$
declare v_room rooms%rowtype; v_time integer;
begin
  select * into v_room from rooms where code=upper(trim(p_code)) for update;
  if v_room.host_id is distinct from auth.uid() then raise exception 'Chỉ host được bắt đầu'; end if;
  if v_room.phase not in ('lobby','finished') then raise exception 'Phiên đang diễn ra'; end if;
  if v_room.phase='finished' then
    delete from answers where room_id=v_room.id;
    update participants set score=0,correct_count=0 where room_id=v_room.id;
    v_room.question_index:=0;
  end if;
  v_time:=coalesce((v_room.quiz_snapshot->v_room.question_index->>'time_seconds')::integer,20);
  update rooms set phase='question',question_index=v_room.question_index,phase_ends_at=clock_timestamp()+make_interval(secs=>v_time) where id=v_room.id;
end $$;

create or replace function public.submit_answer(p_code text,p_selected_index integer)
returns integer language plpgsql security definer set search_path = public
as $$
declare v_room rooms%rowtype; v_question jsonb; v_correct boolean; v_total_ms integer; v_response_ms integer; v_points integer;
begin
  select * into v_room from rooms where code=upper(trim(p_code)) for update;
  if not public.is_room_member(v_room.id) then raise exception 'Bạn không thuộc phòng'; end if;
  if v_room.phase<>'question' or v_room.phase_ends_at<=clock_timestamp() then raise exception 'Đã hết thời gian trả lời'; end if;
  v_question:=v_room.quiz_snapshot->v_room.question_index;
  if p_selected_index<0 or p_selected_index>=jsonb_array_length(v_question->'answers') then raise exception 'Đáp án không hợp lệ'; end if;
  v_correct:=p_selected_index=(v_question->>'correct_index')::integer;
  v_total_ms:=greatest(1000,coalesce((v_question->>'time_seconds')::integer,20)*1000);
  v_response_ms:=greatest(0,v_total_ms-(extract(epoch from (v_room.phase_ends_at-clock_timestamp()))*1000)::integer);
  v_points:=case when v_correct then 500+greatest(0,round(500*(1-v_response_ms::numeric/v_total_ms)))::integer else 0 end;
  insert into answers(room_id,question_index,user_id,selected_index,is_correct,response_ms,awarded_points)
    values(v_room.id,v_room.question_index,auth.uid(),p_selected_index,v_correct,v_response_ms,v_points);
  update participants set score=score+v_points,correct_count=correct_count+(case when v_correct then 1 else 0 end) where room_id=v_room.id and user_id=auth.uid();
  return v_points;
exception when unique_violation then raise exception 'Bạn đã trả lời câu này';
end $$;

create or replace function public.reveal_answer(p_code text)
returns void language plpgsql security definer set search_path = public
as $$
declare v_room rooms%rowtype;
begin
  select * into v_room from rooms where code=upper(trim(p_code)) for update;
  if v_room.host_id is distinct from auth.uid() then raise exception 'Chỉ host được công bố'; end if;
  update rooms set phase='reveal',phase_ends_at=clock_timestamp() where id=v_room.id;
end $$;

create or replace function public.next_question(p_code text)
returns void language plpgsql security definer set search_path = public
as $$
declare v_room rooms%rowtype; v_next integer; v_time integer;
begin
  select * into v_room from rooms where code=upper(trim(p_code)) for update;
  if v_room.host_id is distinct from auth.uid() then raise exception 'Chỉ host được chuyển câu'; end if;
  if v_room.phase='question' and v_room.phase_ends_at>clock_timestamp() then raise exception 'Chưa công bố đáp án'; end if;
  v_next:=v_room.question_index+1;
  if v_next>=jsonb_array_length(v_room.quiz_snapshot) then update rooms set phase='finished',phase_ends_at=null where id=v_room.id;
  else
    v_time:=coalesce((v_room.quiz_snapshot->v_next->>'time_seconds')::integer,20);
    update rooms set phase='question',question_index=v_next,phase_ends_at=clock_timestamp()+make_interval(secs=>v_time) where id=v_room.id;
  end if;
end $$;

create or replace function public.get_room_snapshot(p_code text)
returns jsonb language plpgsql stable security definer set search_path = public
as $$
declare v_room rooms%rowtype; v_participant participants%rowtype; v_question jsonb; v_phase text; v_selected integer;
begin
  select * into v_room from rooms where code=upper(trim(p_code));
  if v_room.id is null then raise exception 'Không tìm thấy phòng'; end if;
  select * into v_participant from participants where room_id=v_room.id and user_id=auth.uid();
  if v_participant.id is null then raise exception 'Hãy tham gia phòng trước'; end if;
  v_phase:=case when v_room.phase='question' and v_room.phase_ends_at<=clock_timestamp() then 'reveal' else v_room.phase end;
  if v_phase in ('question','reveal') then
    v_question:=v_room.quiz_snapshot->v_room.question_index;
    if v_phase='question' then v_question:=v_question-'correct_index'-'explanation'; end if;
    select selected_index into v_selected from answers where room_id=v_room.id and question_index=v_room.question_index and user_id=auth.uid();
  end if;
  return jsonb_build_object(
    'room_id',v_room.id,'code',v_room.code,'phase',v_phase,'question_index',v_room.question_index,
    'question_count',jsonb_array_length(v_room.quiz_snapshot),'phase_ends_at',v_room.phase_ends_at,
    'is_host',v_room.host_id=auth.uid(),'current_player_id',v_participant.id,'question',v_question,'selected_index',v_selected,
    'players',(select coalesce(jsonb_agg(jsonb_build_object('id',x.id,'name',x.name,'score',x.score,'correct_count',x.correct_count,'rank',x.rank) order by x.rank),'[]'::jsonb)
      from (select p.*,row_number() over(order by score desc,correct_count desc,joined_at asc) rank from participants p where room_id=v_room.id) x)
  );
end $$;

revoke all on public.quiz_sets,public.rooms,public.participants,public.answers from anon,authenticated;
revoke execute on function public.create_room(text),public.join_room(text,text),public.start_room(text),public.submit_answer(text,integer),public.reveal_answer(text),public.next_question(text),public.get_room_snapshot(text) from public,anon;
grant select on public.quiz_sets,public.rooms,public.participants,public.answers to authenticated;
grant execute on function public.create_room(text),public.join_room(text,text),public.start_room(text),public.submit_answer(text,integer),public.reveal_answer(text),public.next_question(text),public.get_room_snapshot(text) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.rooms;
exception when duplicate_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.participants;
exception when duplicate_object then null; end $$;

insert into public.quiz_sets(title,description,questions)
select 'Engineering Essentials','Git, Deploy, Web, React, PHP và Laravel',
$$[
 {"id":"npm-1","category":"npm & pnpm","level":"Cơ bản","prompt":"Khác biệt cốt lõi trong cách npm và pnpm lưu dependencies là gì?","answers":[{"text":"npm luôn tải từ CDN riêng"},{"text":"pnpm dùng content-addressable store và liên kết package"},{"text":"pnpm không tạo node_modules"},{"text":"npm không hỗ trợ lockfile"}],"correct_index":1,"explanation":"pnpm lưu một bản package trong kho dùng chung rồi liên kết vào từng project, giúp tiết kiệm dung lượng và thường cài nhanh hơn.","time_seconds":20},
 {"id":"git-1","category":"Git","level":"Trung bình","prompt":"Lệnh nào đưa commit gần nhất về staging nhưng giữ nguyên thay đổi?","answers":[{"text":"git reset --soft HEAD~1"},{"text":"git reset --hard HEAD~1"},{"text":"git revert HEAD"},{"text":"git restore ."}],"correct_index":0,"explanation":"reset --soft di chuyển HEAD nhưng giữ thay đổi trong index. --hard xóa thay đổi, còn revert tạo commit đảo ngược mới.","time_seconds":15},
 {"id":"js-1","category":"JavaScript","level":"Cơ bản","prompt":"Kết quả của typeof null trong JavaScript là gì?","answers":[{"text":"null"},{"text":"undefined"},{"text":"object"},{"text":"number"}],"correct_index":2,"explanation":"typeof null trả về object do một lỗi thiết kế lịch sử. Kiểm tra null chính xác bằng value === null.","time_seconds":15},
 {"id":"laravel-1","category":"Laravel","level":"Nâng cao","prompt":"Cách an toàn nhất để tránh hai request cùng đặt một slot còn trống?","answers":[{"text":"Kiểm tra exists() trước rồi insert"},{"text":"Dùng cache 1 giây"},{"text":"Transaction + row lock hoặc unique constraint"},{"text":"Chạy request qua queue"}],"correct_index":2,"explanation":"Transaction với row lock hoặc unique constraint giúp database bảo vệ invariant trước race condition.","time_seconds":25},
 {"id":"react-1","category":"React","level":"Trung bình","prompt":"Vì sao không nên dùng array index làm key cho danh sách có thể sắp xếp?","answers":[{"text":"React không nhận key dạng số"},{"text":"State có thể gắn nhầm phần tử"},{"text":"CSS selector sẽ lỗi"},{"text":"Index chỉ dùng ở server"}],"correct_index":1,"explanation":"Index đại diện vị trí, không đại diện danh tính. Khi sắp xếp, React có thể tái sử dụng component và local state cho sai item.","time_seconds":20},
 {"id":"deploy-1","category":"Deploy","level":"Trung bình","prompt":"Blue-green deployment giảm rủi ro bằng cách nào?","answers":[{"text":"Deploy trực tiếp trên server đang chạy"},{"text":"Duy trì hai môi trường và chuyển traffic"},{"text":"Chỉ deploy vào ban đêm"},{"text":"Tự động bỏ qua migration lỗi"}],"correct_index":1,"explanation":"Bản mới được kiểm tra trên môi trường chưa nhận traffic; sau đó chuyển traffic và có thể rollback nhanh.","time_seconds":20}
]$$::jsonb
where not exists(select 1 from public.quiz_sets);
