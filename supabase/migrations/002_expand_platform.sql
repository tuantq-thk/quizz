-- V2: Admin CRUD, quiz builder, OAuth host history, CSV support API and analytics.
-- Có thể chạy an toàn sau schema.sql của V1.

-- Sửa trực tiếp lỗi 42883 trên các project đã cài V1.
create or replace function public.generate_room_code()
returns text language plpgsql volatile security definer set search_path=public
as $$
declare result text;
begin
  loop
    result:=upper(substr(md5(random()::text||clock_timestamp()::text),1,6));
    exit when not exists(select 1 from public.rooms where code=result);
  end loop;
  return result;
end $$;

create table if not exists public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 1 and 60),
  color text not null default '#6946ff' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  created_by uuid references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.questions (
  id uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.categories(id),
  prompt text not null check (char_length(trim(prompt)) between 5 and 500),
  level text not null check (level in ('Cơ bản','Trung bình','Nâng cao')),
  time_seconds integer not null default 20 check (time_seconds between 5 and 120),
  explanation text not null check (char_length(trim(explanation)) between 5 and 2000),
  created_by uuid references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.question_options (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.questions(id) on delete cascade,
  option_index integer not null check (option_index between 0 and 5),
  text text not null check (char_length(trim(text)) between 1 and 300),
  is_correct boolean not null default false,
  unique(question_id,option_index)
);

alter table public.quiz_sets drop constraint if exists quiz_sets_questions_check;
alter table public.quiz_sets alter column questions set default '[]'::jsonb;

create table if not exists public.quiz_set_items (
  quiz_set_id uuid not null references public.quiz_sets(id) on delete cascade,
  question_id uuid not null references public.questions(id) on delete cascade,
  position integer not null default 0,
  primary key(quiz_set_id,question_id)
);

alter table public.rooms add column if not exists finished_at timestamptz;
alter table public.categories enable row level security;
alter table public.questions enable row level security;
alter table public.question_options enable row level security;
alter table public.quiz_set_items enable row level security;

drop policy if exists "read accessible categories" on public.categories;
create policy "read accessible categories" on public.categories for select to authenticated using (created_by is null or created_by=auth.uid());
drop policy if exists "owners manage categories" on public.categories;
create policy "owners manage categories" on public.categories for all to authenticated using (created_by=auth.uid()) with check (created_by=auth.uid());
drop policy if exists "read accessible questions" on public.questions;
create policy "read accessible questions" on public.questions for select to authenticated using (created_by is null or created_by=auth.uid());
drop policy if exists "owners manage questions" on public.questions;
create policy "owners manage questions" on public.questions for all to authenticated using (created_by=auth.uid()) with check (created_by=auth.uid());
drop policy if exists "read accessible options" on public.question_options;
create policy "read accessible options" on public.question_options for select to authenticated using (exists(select 1 from public.questions q where q.id=question_id and (q.created_by is null or q.created_by=auth.uid())));
drop policy if exists "owners manage options" on public.question_options;
create policy "owners manage options" on public.question_options for all to authenticated using (exists(select 1 from public.questions q where q.id=question_id and q.created_by=auth.uid())) with check (exists(select 1 from public.questions q where q.id=question_id and q.created_by=auth.uid()));
drop policy if exists "read accessible set items" on public.quiz_set_items;
create policy "read accessible set items" on public.quiz_set_items for select to authenticated using (exists(select 1 from public.quiz_sets s where s.id=quiz_set_id and (s.is_public or s.created_by=auth.uid())));
drop policy if exists "owners manage set items" on public.quiz_set_items;
create policy "owners manage set items" on public.quiz_set_items for all to authenticated using (exists(select 1 from public.quiz_sets s where s.id=quiz_set_id and s.created_by=auth.uid())) with check (exists(select 1 from public.quiz_sets s where s.id=quiz_set_id and s.created_by=auth.uid()));
drop policy if exists "owners manage quiz sets" on public.quiz_sets;
create policy "owners manage quiz sets" on public.quiz_sets for all to authenticated using (created_by=auth.uid()) with check (created_by=auth.uid());

-- Chuyển bộ câu hỏi JSON V1 sang model chuẩn hóa, chỉ chạy khi chưa có dữ liệu V2.
do $$
declare v_set public.quiz_sets%rowtype; v_item jsonb; v_category_id uuid; v_question_id uuid; v_option jsonb; v_index integer; v_position integer;
begin
  if not exists(select 1 from public.questions) then
    for v_set in select * from public.quiz_sets where jsonb_array_length(questions)>0 loop
      v_position:=0;
      for v_item in select value from jsonb_array_elements(v_set.questions) loop
        select id into v_category_id from public.categories where created_by is null and name=v_item->>'category' limit 1;
        if v_category_id is null then insert into public.categories(name,color) values(v_item->>'category','#6946ff') returning id into v_category_id; end if;
        insert into public.questions(category_id,prompt,level,time_seconds,explanation)
          values(v_category_id,v_item->>'prompt',coalesce(v_item->>'level','Cơ bản'),coalesce((v_item->>'time_seconds')::integer,20),coalesce(v_item->>'explanation','Xem lại tài liệu của chủ đề này.')) returning id into v_question_id;
        v_index:=0;
        for v_option in select value from jsonb_array_elements(v_item->'answers') loop
          insert into public.question_options(question_id,option_index,text,is_correct) values(v_question_id,v_index,v_option->>'text',v_index=(v_item->>'correct_index')::integer);
          v_index:=v_index+1;
        end loop;
        insert into public.quiz_set_items(quiz_set_id,question_id,position) values(v_set.id,v_question_id,v_position) on conflict do nothing;
        v_position:=v_position+1;
      end loop;
    end loop;
  end if;
end $$;

create or replace function public.require_host_account()
returns void language plpgsql stable security definer set search_path=public
as $$ begin
  if auth.uid() is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,true) then
    raise exception 'Hãy đăng nhập Google hoặc GitHub để dùng trang quản trị';
  end if;
end $$;

create or replace function public.admin_catalog()
returns jsonb language sql stable security definer set search_path=public
as $$
select jsonb_build_object(
  'categories',(select coalesce(jsonb_agg(to_jsonb(c) order by c.name),'[]') from categories c where c.created_by is null or c.created_by=auth.uid()),
  'questions',(select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'category_id',q.category_id,'prompt',q.prompt,'level',q.level,'time_seconds',q.time_seconds,'explanation',q.explanation,'editable',q.created_by=auth.uid(),'answers',(select jsonb_agg(jsonb_build_object('text',o.text,'is_correct',o.is_correct) order by o.option_index) from question_options o where o.question_id=q.id)) order by q.updated_at desc),'[]') from questions q where q.created_by is null or q.created_by=auth.uid()),
  'quiz_sets',(select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'title',s.title,'description',s.description,'is_public',s.is_public,'editable',s.created_by=auth.uid(),'question_ids',(select coalesce(jsonb_agg(i.question_id order by i.position),'[]') from quiz_set_items i where i.quiz_set_id=s.id)) order by s.created_at desc),'[]') from quiz_sets s where s.is_public or s.created_by=auth.uid())
) $$;

create or replace function public.admin_save_category(p_id uuid,p_name text,p_color text)
returns uuid language plpgsql security definer set search_path=public
as $$ declare v_id uuid; begin
  perform require_host_account();
  if p_id is null then insert into categories(name,color,created_by) values(trim(p_name),p_color,auth.uid()) returning id into v_id;
  else update categories set name=trim(p_name),color=p_color where id=p_id and created_by=auth.uid() returning id into v_id; end if;
  if v_id is null then raise exception 'Không tìm thấy danh mục hoặc bạn không có quyền sửa'; end if; return v_id;
end $$;

create or replace function public.admin_delete_category(p_id uuid)
returns void language plpgsql security definer set search_path=public
as $$ begin perform require_host_account(); delete from categories where id=p_id and created_by=auth.uid(); if not found then raise exception 'Không thể xóa danh mục hệ thống hoặc danh mục đang được dùng'; end if; exception when foreign_key_violation then raise exception 'Hãy chuyển hoặc xóa các câu hỏi trong danh mục trước'; end $$;

create or replace function public.admin_save_question(p_id uuid,p_category_id uuid,p_prompt text,p_level text,p_time_seconds integer,p_explanation text,p_answers jsonb)
returns uuid language plpgsql security definer set search_path=public
as $$ declare v_id uuid; v_answer jsonb; v_index integer:=0; begin
  perform require_host_account();
  if jsonb_array_length(p_answers)<2 or (select count(*) from jsonb_array_elements(p_answers) a where (a->>'is_correct')::boolean)<>1 then raise exception 'Cần ít nhất 2 lựa chọn và đúng 1 đáp án'; end if;
  if p_id is null then insert into questions(category_id,prompt,level,time_seconds,explanation,created_by) values(p_category_id,trim(p_prompt),p_level,p_time_seconds,trim(p_explanation),auth.uid()) returning id into v_id;
  else update questions set category_id=p_category_id,prompt=trim(p_prompt),level=p_level,time_seconds=p_time_seconds,explanation=trim(p_explanation),updated_at=now() where id=p_id and created_by=auth.uid() returning id into v_id; end if;
  if v_id is null then raise exception 'Không tìm thấy câu hỏi hoặc bạn không có quyền sửa'; end if;
  delete from question_options where question_id=v_id;
  for v_answer in select value from jsonb_array_elements(p_answers) loop insert into question_options(question_id,option_index,text,is_correct) values(v_id,v_index,trim(v_answer->>'text'),(v_answer->>'is_correct')::boolean); v_index:=v_index+1; end loop;
  return v_id;
end $$;

create or replace function public.admin_delete_question(p_id uuid)
returns void language plpgsql security definer set search_path=public
as $$ begin perform require_host_account(); delete from questions where id=p_id and created_by=auth.uid(); if not found then raise exception 'Không thể xóa câu hỏi hệ thống'; end if; end $$;

create or replace function public.admin_save_quiz_set(p_id uuid,p_title text,p_description text,p_question_ids uuid[],p_is_public boolean)
returns uuid language plpgsql security definer set search_path=public
as $$ declare v_id uuid; v_q uuid; v_position integer:=0; begin
  perform require_host_account(); if cardinality(p_question_ids)<1 then raise exception 'Bộ đề cần ít nhất 1 câu hỏi'; end if;
  if p_id is null then insert into quiz_sets(title,description,questions,is_public,created_by) values(trim(p_title),trim(p_description),'[]',p_is_public,auth.uid()) returning id into v_id;
  else update quiz_sets set title=trim(p_title),description=trim(p_description),is_public=p_is_public where id=p_id and created_by=auth.uid() returning id into v_id; end if;
  if v_id is null then raise exception 'Không tìm thấy bộ đề hoặc bạn không có quyền sửa'; end if;
  delete from quiz_set_items where quiz_set_id=v_id;
  foreach v_q in array p_question_ids loop insert into quiz_set_items(quiz_set_id,question_id,position) select v_id,v_q,v_position where exists(select 1 from questions q where q.id=v_q and (q.created_by is null or q.created_by=auth.uid())); v_position:=v_position+1; end loop;
  return v_id;
end $$;

create or replace function public.admin_delete_quiz_set(p_id uuid)
returns void language plpgsql security definer set search_path=public
as $$ begin perform require_host_account(); delete from quiz_sets where id=p_id and created_by=auth.uid(); if not found then raise exception 'Không thể xóa bộ đề hệ thống'; end if; exception when foreign_key_violation then raise exception 'Bộ đề đã có lịch sử phiên, hãy chuyển sang riêng tư thay vì xóa'; end $$;

drop function if exists public.create_room(text);
create function public.create_room(p_host_name text,p_quiz_set_id uuid default null,p_level text default null,p_question_count integer default null,p_random boolean default true)
returns text language plpgsql security definer set search_path=public
as $$
declare v_set quiz_sets%rowtype; v_room rooms%rowtype; v_questions jsonb; v_count integer;
begin
  if auth.uid() is null then raise exception 'Bạn chưa có phiên đăng nhập'; end if;
  if char_length(trim(p_host_name)) not between 1 and 24 then raise exception 'Tên phải có 1–24 ký tự'; end if;
  select * into v_set from quiz_sets where (p_quiz_set_id is null or id=p_quiz_set_id) and (is_public or created_by=auth.uid()) order by case when p_quiz_set_id is not null then 0 else 1 end,created_at limit 1;
  if v_set.id is null then raise exception 'Không tìm thấy bộ đề'; end if;
  v_count:=least(greatest(coalesce(p_question_count,999),1),100);
  select coalesce(jsonb_agg(x.payload order by x.sort_key),'[]'::jsonb) into v_questions from (
    select jsonb_build_object('id',q.id,'category',c.name,'level',q.level,'prompt',q.prompt,'time_seconds',q.time_seconds,'explanation',q.explanation,'correct_index',(select o.option_index from question_options o where o.question_id=q.id and o.is_correct limit 1),'answers',(select jsonb_agg(jsonb_build_object('text',o.text) order by o.option_index) from question_options o where o.question_id=q.id)) payload,
      case when p_random then random() else i.position::double precision end sort_key
    from quiz_set_items i join questions q on q.id=i.question_id join categories c on c.id=q.category_id
    where i.quiz_set_id=v_set.id and (p_level is null or p_level='Tất cả' or q.level=p_level)
    order by sort_key limit v_count
  ) x;
  if jsonb_array_length(v_questions)=0 then raise exception 'Bộ đề không có câu phù hợp với level đã chọn'; end if;
  insert into rooms(code,host_id,quiz_set_id,quiz_snapshot) values(generate_room_code(),auth.uid(),v_set.id,v_questions) returning * into v_room;
  insert into participants(room_id,user_id,name) values(v_room.id,auth.uid(),trim(p_host_name)); return v_room.code;
end $$;

create or replace function public.get_host_history()
returns jsonb language sql stable security definer set search_path=public
as $$ select coalesce(jsonb_agg(row_data order by created_at desc),'[]') from (
  select r.created_at,jsonb_build_object('id',r.id,'code',r.code,'title',s.title,'phase',r.phase,'created_at',r.created_at,'question_count',jsonb_array_length(r.quiz_snapshot),'player_count',(select count(*) from participants p where p.room_id=r.id),'top_player',(select p.name from participants p where p.room_id=r.id order by p.score desc,p.joined_at limit 1),'top_score',coalesce((select p.score from participants p where p.room_id=r.id order by p.score desc,p.joined_at limit 1),0)) row_data
  from rooms r join quiz_sets s on s.id=r.quiz_set_id where r.host_id=auth.uid()
) x $$;

create or replace function public.get_team_analytics()
returns jsonb language sql stable security definer set search_path=public
as $$ select jsonb_build_object(
  'sessions',(select count(*) from rooms where host_id=auth.uid()),
  'players',(select count(distinct p.user_id) from participants p join rooms r on r.id=p.room_id where r.host_id=auth.uid()),
  'avg_response_ms',coalesce((select round(avg(a.response_ms)) from answers a join rooms r on r.id=a.room_id where r.host_id=auth.uid()),0),
  'accuracy',coalesce((select round(100.0*count(*) filter(where a.is_correct)/nullif(count(*),0),1) from answers a join rooms r on r.id=a.room_id where r.host_id=auth.uid()),0),
  'hardest_questions',(select coalesce(jsonb_agg(to_jsonb(h) order by h.accuracy asc),'[]') from (select r.quiz_snapshot->a.question_index->>'prompt' prompt,count(*) attempts,round(100.0*count(*) filter(where a.is_correct)/count(*),1) accuracy from answers a join rooms r on r.id=a.room_id where r.host_id=auth.uid() group by prompt order by accuracy limit 8) h),
  'weekly',(select coalesce(jsonb_agg(to_jsonb(w) order by w.week),'[]') from (select date_trunc('week',a.answered_at)::date week,round(avg(a.awarded_points)) avg_score,count(*) answers from answers a join rooms r on r.id=a.room_id where r.host_id=auth.uid() and a.answered_at>=now()-interval '12 weeks' group by 1) w)
) $$;

revoke execute on function public.admin_catalog(),public.admin_save_category(uuid,text,text),public.admin_delete_category(uuid),public.admin_save_question(uuid,uuid,text,text,integer,text,jsonb),public.admin_delete_question(uuid),public.admin_save_quiz_set(uuid,text,text,uuid[],boolean),public.admin_delete_quiz_set(uuid),public.create_room(text,uuid,text,integer,boolean),public.get_host_history(),public.get_team_analytics() from public,anon;
grant execute on function public.admin_catalog(),public.admin_save_category(uuid,text,text),public.admin_delete_category(uuid),public.admin_save_question(uuid,uuid,text,text,integer,text,jsonb),public.admin_delete_question(uuid),public.admin_save_quiz_set(uuid,text,text,uuid[],boolean),public.admin_delete_quiz_set(uuid),public.create_room(text,uuid,text,integer,boolean),public.get_host_history(),public.get_team_analytics() to authenticated;
grant select on public.categories,public.questions,public.question_options,public.quiz_set_items to authenticated;
