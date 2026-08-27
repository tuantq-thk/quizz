-- Chạy file này nếu bạn chỉ muốn sửa ngay lỗi:
-- function gen_random_bytes(integer) does not exist (SQLSTATE 42883)
-- Migration 002_expand_platform.sql cũng đã chứa bản sửa tương đương.

create or replace function public.generate_room_code()
returns text
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  result text;
begin
  loop
    result := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    exit when not exists(select 1 from public.rooms where code = result);
  end loop;
  return result;
end;
$$;
