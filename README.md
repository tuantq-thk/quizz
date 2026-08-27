# Team Quiz Arena

Ứng dụng quiz kỹ thuật realtime dành cho team. Host tạo phòng, thành viên join bằng mã hoặc link; mọi thiết bị nhận cùng câu hỏi, countdown dựa trên timestamp của server và bảng xếp hạng cập nhật trực tiếp.

## Tính năng

- Host tạo phòng 6 ký tự và gửi link mời.
- Thành viên tham gia không cần đăng ký tài khoản thủ công.
- Countdown đồng bộ theo `phase_ends_at` của database.
- Server chấm đáp án, tính điểm theo độ chính xác và tốc độ.
- Không gửi đáp án đúng xuống client trước lúc công bố.
- Host có thể công bố sớm, chuyển câu hoặc bắt đầu lại.
- Bảng điểm, số câu đúng và thứ hạng cập nhật realtime.
- Giao diện responsive cho desktop, tablet và điện thoại.
- Row Level Security giới hạn dữ liệu theo thành viên trong phòng.

## Kiến trúc

```text
Vercel (Vite + React)
        │
        ├── Supabase Auth: anonymous user
        ├── PostgreSQL: phòng, người chơi, câu trả lời
        ├── RPC: server-authoritative game actions
        └── Realtime: rooms + participants changes
```

Vercel chỉ phục vụ frontend tĩnh. Toàn bộ state quan trọng được xử lý bằng PostgreSQL function trên Supabase, nên refresh trang hoặc mở từ nhiều thiết bị không làm mất phiên.

## 1. Tạo Supabase project

1. Tạo project tại Supabase.
2. Vào **Authentication → Providers → Anonymous Sign-Ins** và bật anonymous sign-in.
3. Mở **SQL Editor**.
4. Dán và chạy toàn bộ file [`supabase/schema.sql`](supabase/schema.sql).
5. Vào **Project Settings → API**, lấy Project URL và publishable/anon key.

Không đưa `service_role` key vào frontend hoặc Vercel. App chỉ cần publishable/anon key; quyền thật được bảo vệ bằng Auth, RLS và các RPC.

## 2. Chạy local

Yêu cầu Node.js 22+ và npm 10+.

```bash
cp .env.example .env.local
```

Điền:

```dotenv
VITE_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
VITE_SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_ANON_KEY
```

Sau đó:

```bash
npm install
npm run dev
```

Mở hai trình duyệt hoặc một cửa sổ thường + một cửa sổ ẩn danh để kiểm tra hai người chơi khác nhau.

## 3. Deploy lên Vercel

### Cách nhanh: import GitHub

```bash
git init
git add .
git commit -m "feat: launch realtime team quiz"
git branch -M main
git remote add origin YOUR_GITHUB_REPOSITORY_URL
git push -u origin main
```

Sau đó:

1. Vào Vercel → **Add New → Project**.
2. Import repository vừa push.
3. Framework preset: **Vite**.
4. Thêm hai Environment Variables:
   - `VITE_SUPABASE_URL`
   - `VITE_SUPABASE_ANON_KEY`
5. Deploy.

### Cách không cần GitHub

```bash
npm install -g vercel
vercel
```

Thêm environment variables trên Vercel Dashboard rồi chạy:

```bash
vercel --prod
```

## Luồng realtime

1. Host gọi `create_room`; server snapshot bộ câu hỏi vào phòng.
2. Player gọi `join_room` bằng mã và tên.
3. Host gọi `start_room`; server đặt `phase_ends_at` bằng thời gian database.
4. Client đếm ngược từ timestamp đó, không tự tạo deadline riêng.
5. Player gọi `submit_answer`; server kiểm tra deadline, chấm đúng/sai và tính điểm.
6. Thay đổi `participants` phát qua Supabase Realtime để mọi máy cập nhật bảng điểm.
7. Khi hết giờ, `get_room_snapshot` mới trả `correct_index` và `explanation`.

## Quy tắc tính điểm

- Sai hoặc hết giờ: `0` điểm.
- Đúng: từ `500` đến `1.000` điểm.
- Trả lời càng sớm, phần điểm tốc độ càng cao.
- Mỗi user chỉ được trả lời một lần cho mỗi câu nhờ unique constraint.

## Kiểm tra trước khi deploy

```bash
npm run lint
npm test
npm run build
```

## Mở rộng tiếp theo

- Trang quản trị CRUD danh mục, câu hỏi và bộ đề.
- Chọn bộ đề, level, số câu và random câu khi tạo phòng.
- Đăng nhập Google/GitHub cho host và lịch sử các phiên.
- CSV import/export câu hỏi.
- Team analytics: câu hay sai, thời gian trung bình, tiến bộ theo tuần.
