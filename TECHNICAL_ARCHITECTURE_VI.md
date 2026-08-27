# Tech Trials — Tài liệu kiến trúc kỹ thuật

> **Mục tiêu của tài liệu:** giúp một lập trình viên đọc source lần đầu có thể hiểu ứng dụng chạy như thế nào, vì sao nhiều người chơi được cùng lúc, realtime thực chất là gì, dữ liệu được bảo vệ ra sao và phải debug ở đâu khi có lỗi.

## 1. Tổng quan sản phẩm

Tech Trials là ứng dụng quiz kỹ thuật dành cho team engineering:

- Host tạo một phòng chơi và nhận mã gồm 6 ký tự.
- Nhiều người dùng mở cùng một URL hoặc nhập cùng mã phòng.
- Tất cả nhìn thấy cùng câu hỏi và cùng thời hạn trả lời.
- Mỗi người trả lời trên thiết bị riêng.
- Database chấm điểm, không tin điểm do trình duyệt gửi lên.
- Bảng xếp hạng cập nhật trên các thiết bị đang mở phòng.
- Khi hết giờ, đáp án đúng và phần giải thích mới được công bố.
- Host điều khiển bắt đầu, công bố sớm, chuyển câu và chơi lại.
- Host đăng nhập Google/GitHub để quản trị nội dung, lịch sử và analytics.

Ứng dụng sử dụng:

| Thành phần | Công nghệ | Trách nhiệm |
| --- | --- | --- |
| Frontend | Vite, React, TypeScript | Hiển thị UI, countdown, nhận thao tác, subscribe realtime |
| Hosting | Vercel | Phân phối HTML/CSS/JavaScript qua CDN |
| Authentication | Supabase Auth | Anonymous player, Google/GitHub host |
| Database | Supabase PostgreSQL | Lưu phòng, người chơi, câu trả lời, bộ đề |
| Business logic | PostgreSQL RPC | Tạo phòng, join, chấm điểm, chuyển trạng thái |
| Realtime | Supabase Realtime | Báo cho client khi phòng hoặc bảng điểm thay đổi |
| Authorization | PostgreSQL RLS | Giới hạn dữ liệu người dùng được đọc |

## 2. Từ điển thuật ngữ

### 2.1. Client

Một tab trình duyệt đang chạy React. Mỗi điện thoại, laptop hoặc cửa sổ ẩn danh là một client riêng.

### 2.2. Server-authoritative

Server là nguồn sự thật cuối cùng. Client có thể đề nghị “tôi chọn đáp án B”, nhưng server quyết định:

- Còn thời gian hay không.
- Người chơi đã trả lời chưa.
- B có đúng không.
- Được cộng bao nhiêu điểm.

Client không được gửi `is_correct=true` hoặc `score=1000` rồi yêu cầu database tin theo.

### 2.3. RPC

Remote Procedure Call. Trong dự án này, RPC là PostgreSQL function được gọi qua Supabase SDK:

```ts
await supabase.rpc("submit_answer", {
  p_code: roomCode,
  p_selected_index: 1,
});
```

### 2.4. Realtime

Realtime không có nghĩa là frontend liên tục hỏi server mỗi 100 ms. Nó có nghĩa là server chủ động gửi tín hiệu qua kết nối WebSocket khi dữ liệu quan trọng thay đổi.

### 2.5. Snapshot

Snapshot là bản sao bộ câu hỏi được đóng băng tại thời điểm tạo phòng. Nếu admin sửa câu hỏi gốc khi trận đấu đang diễn ra, phòng cũ vẫn dùng nội dung cũ để bảo đảm công bằng và giữ lịch sử chính xác.

### 2.6. RLS

Row Level Security là chính sách PostgreSQL quyết định user hiện tại được phép đọc hàng dữ liệu nào.

## 3. Kiến trúc tổng thể

```mermaid
flowchart TD
    H["Host Browser"] --> V["Vercel CDN"]
    P1["Player A Browser"] --> V
    P2["Player B Browser"] --> V
    V --> A["React Application"]
    A --> AUTH["Supabase Auth"]
    A --> RPC["PostgreSQL RPC"]
    A <--> RT["Supabase Realtime"]
    RPC --> DB[("PostgreSQL")]
    RT --> DB
```

Điểm quan trọng:

1. Vercel không giữ state của phòng.
2. Refresh trang không xóa phòng vì state nằm trong PostgreSQL.
3. Hai client không giao tiếp trực tiếp với nhau.
4. Mọi client giao tiếp với cùng Supabase project.
5. Realtime chỉ là kênh thông báo; PostgreSQL vẫn là nguồn dữ liệu chuẩn.

## 4. Vì sao nhiều người có thể chơi cùng lúc?

Mỗi người chơi có:

- Một Supabase user riêng.
- Một hàng riêng trong bảng `participants`.
- Một kết nối Realtime riêng.
- Một hàng câu trả lời riêng trong bảng `answers` cho từng câu.

Tất cả cùng tham chiếu đến một `rooms.id`.

Ví dụ:

```text
rooms
└── room_id = R01, code = ABC123
    ├── participant = Tuấn, user_id = U01
    ├── participant = Lan,  user_id = U02
    └── participant = Minh, user_id = U03
```

Khi ba người trả lời gần như đồng thời:

1. Mỗi request mở một transaction riêng ở PostgreSQL.
2. RPC `submit_answer()` khóa hàng phòng bằng `FOR UPDATE`.
3. Các request được xử lý tuần tự tại đoạn cần tính thời gian/điểm.
4. Unique constraint ngăn một user trả lời hai lần cùng câu.
5. Mỗi lần cập nhật điểm tạo một database change event.
6. Realtime chuyển event đến mọi client thuộc phòng.

Không có biến JavaScript dùng chung giữa các máy. “Chơi cùng” xảy ra vì các máy cùng đọc và thay đổi một state chung trong database.

## 5. Luồng tạo phòng

```mermaid
sequenceDiagram
    participant H as Host
    participant UI as React
    participant RPC as create_room
    participant DB as PostgreSQL

    H->>UI: Chọn bộ đề, level, số câu, random
    UI->>RPC: p_host_name + settings
    RPC->>DB: Kiểm tra user và bộ đề
    RPC->>DB: Lọc/chọn câu hỏi
    RPC->>DB: Tạo quiz_snapshot
    RPC->>DB: Insert rooms
    RPC->>DB: Insert host vào participants
    RPC-->>UI: Mã phòng ABC123
    UI->>UI: Chuyển URL thành ?room=ABC123
```

### 5.1. Mã phòng được tạo thế nào?

Hàm `generate_room_code()` tạo chuỗi 6 ký tự và lặp lại nếu code đã tồn tại:

```sql
result := upper(
  substr(
    md5(random()::text || clock_timestamp()::text),
    1,
    6
  )
);
```

Sau đó database kiểm tra:

```sql
not exists(select 1 from rooms where code = result)
```

Cột `rooms.code` còn có unique constraint. Vì vậy, ngay cả khi hai request vô tình sinh cùng code, database vẫn không cho lưu hai phòng trùng mã.

### 5.2. Vì sao không còn dùng `gen_random_bytes()`?

Một số Supabase project đặt extension function ngoài `public` schema. Function cũ đặt:

```sql
set search_path = public
```

nên PostgreSQL không tìm thấy `gen_random_bytes(integer)` và trả SQLSTATE `42883`. Bản mới không phụ thuộc extension này.

## 6. Luồng join phòng

Player thực hiện:

```ts
await supabase.rpc("join_room", {
  p_code: code,
  p_name: name,
});
```

RPC xử lý:

1. Chuẩn hóa code thành chữ hoa.
2. Tìm phòng theo code.
3. Từ chối người mới nếu phiên đã bắt đầu.
4. Insert một hàng `participants`.
5. Nếu user đã ở trong phòng, chỉ cập nhật tên bằng `ON CONFLICT`.

Unique constraint:

```sql
unique(room_id, user_id)
```

giúp một Supabase user không xuất hiện hai lần trong cùng phòng.

## 7. Realtime thực sự hoạt động thế nào?

### 7.1. Frontend subscribe thay đổi

Khi đã có `snapshot.room_id`, React mở một channel:

```ts
const channel = supabase
  .channel(`room:${snapshot.room_id}`)
  .on(
    "postgres_changes",
    {
      event: "*",
      schema: "public",
      table: "rooms",
      filter: `id=eq.${snapshot.room_id}`,
    },
    () => refresh(),
  )
  .on(
    "postgres_changes",
    {
      event: "*",
      schema: "public",
      table: "participants",
      filter: `room_id=eq.${snapshot.room_id}`,
    },
    () => refresh(),
  )
  .subscribe();
```

Client theo dõi hai bảng:

- `rooms`: trạng thái, câu hiện tại, deadline.
- `participants`: tên, điểm, số câu đúng, bảng xếp hạng.

### 7.2. Server không gửi toàn bộ snapshot qua Realtime

Event Realtime chỉ được dùng như tín hiệu “dữ liệu đã thay đổi”. Khi nhận tín hiệu, client gọi lại:

```ts
supabase.rpc("get_room_snapshot", { p_code: roomCode });
```

Cách này có ba lợi ích:

1. Mọi dữ liệu trả về đi qua cùng một rule bảo mật.
2. Logic ẩn/hiện đáp án chỉ nằm ở server.
3. Client không phải tự ghép nhiều event thành state hoàn chỉnh.

### 7.3. Database phải bật publication

Schema có:

```sql
alter publication supabase_realtime add table public.rooms;
alter publication supabase_realtime add table public.participants;
```

Nếu quên bước này:

- Request API vẫn chạy.
- Điểm vẫn được lưu.
- Nhưng các tab khác không tự cập nhật cho đến khi refresh thủ công.

### 7.4. Cleanup kết nối

Khi rời phòng hoặc component unmount:

```ts
supabase.removeChannel(channel);
```

Việc cleanup tránh giữ connection cũ và tránh một event bị xử lý nhiều lần.

## 8. Đồng bộ countdown giữa nhiều thiết bị

### 8.1. Cách không nên làm

Host gửi “bắt đầu 20 giây”, rồi mỗi client tự chạy:

```ts
setSeconds(20);
```

Vấn đề:

- Player A nhận event ở 10:00:00.100.
- Player B nhận event ở 10:00:00.800.
- Hai máy lệch 700 ms.
- Tab bị background có thể làm `setInterval` bị trình duyệt throttle.
- User có thể chỉnh state JavaScript.

### 8.2. Cách dự án đang dùng

Server ghi một thời điểm tuyệt đối:

```sql
phase_ends_at = clock_timestamp() + make_interval(secs => 20)
```

Mỗi client tự tính thời gian còn lại:

```ts
Math.ceil(
  (new Date(phaseEndsAt).getTime() - Date.now()) / 1000,
);
```

Client không cần cùng nhận event tại một millisecond. Chỉ cần cùng có một `phase_ends_at`.

### 8.3. Countdown UI và deadline thật khác nhau

Countdown trên màn hình là trải nghiệm người dùng. Deadline thật được kiểm tra lại ở database:

```sql
if room.phase <> 'question'
   or room.phase_ends_at <= clock_timestamp()
then
  raise exception 'Đã hết thời gian trả lời';
end if;
```

Ngay cả khi client hiển thị sai 1 giây do clock máy lệch, server vẫn không nhận đáp án quá hạn.

### 8.4. Giới hạn hiện tại

Frontend dùng `Date.now()` của thiết bị để hiển thị. Nếu đồng hồ máy người dùng sai nhiều, countdown có thể nhìn lệch dù server chấm vẫn đúng. Phiên bản nâng cao có thể gọi một endpoint server-time để tính `clockOffset`:

```text
clockOffset = serverNow - clientNow
displayNow = Date.now() + clockOffset
```

## 9. State machine của phòng

```mermaid
stateDiagram-v2
    [*] --> lobby: create_room
    lobby --> question: start_room
    question --> reveal: Hết giờ
    question --> reveal: Host công bố sớm
    reveal --> question: next_question
    reveal --> finished: Hết bộ đề
    finished --> question: Chơi lại
```

### 9.1. `lobby`

- Người chơi được phép join.
- Chưa có deadline.
- Host có nút bắt đầu.

### 9.2. `question`

- Có `question_index` hiện tại.
- Có `phase_ends_at`.
- Player được submit đúng một lần.
- Snapshot chưa chứa `correct_index` và `explanation`.

### 9.3. `reveal`

- Không nhận thêm đáp án.
- Snapshot chứa đáp án đúng và giải thích.
- Host có thể chuyển câu.

### 9.4. `finished`

- Không còn deadline.
- Hiển thị bảng xếp hạng chung cuộc.
- Host có thể gọi `start_room()` để reset điểm và chơi lại.

## 10. Snapshot: không để admin sửa giữa trận

Khi tạo phòng, server build JSON tương tự:

```json
[
  {
    "id": "question-uuid",
    "category": "Git",
    "level": "Trung bình",
    "prompt": "git reset --soft làm gì?",
    "time_seconds": 20,
    "correct_index": 0,
    "explanation": "...",
    "answers": [
      { "text": "Giữ thay đổi ở staging" },
      { "text": "Xóa toàn bộ thay đổi" }
    ]
  }
]
```

JSON được lưu vào `rooms.quiz_snapshot`.

Lý do snapshot:

- Lịch sử phiên không thay đổi khi câu hỏi gốc được sửa.
- Analytics vẫn biết lúc đó người chơi đã nhìn thấy câu gì.
- Thứ tự random được đóng băng.
- Tất cả người chơi trong phòng nhận cùng một tập câu hỏi.

## 11. Cách server giấu đáp án đúng

Trong `get_room_snapshot()`:

```sql
if phase = 'question' then
  question := question - 'correct_index' - 'explanation';
end if;
```

Điều này quan trọng hơn việc chỉ “ẩn bằng CSS”. Nếu server vẫn trả:

```json
{ "correct_index": 2 }
```

thì người chơi có thể mở DevTools → Network để xem đáp án.

Ở trạng thái `question`, key bí mật không xuất hiện trong response. Chỉ khi:

- Host chuyển sang `reveal`, hoặc
- `phase_ends_at <= clock_timestamp()`

thì server mới trả đáp án.

## 12. Submit và chấm điểm

```mermaid
sequenceDiagram
    participant P as Player
    participant UI as React
    participant RPC as submit_answer
    participant DB as PostgreSQL
    participant RT as Realtime

    P->>UI: Chọn đáp án B
    UI->>RPC: room code + selected index
    RPC->>DB: Lock room FOR UPDATE
    RPC->>DB: Kiểm tra phase/deadline
    RPC->>DB: So sánh correct_index
    RPC->>DB: Insert answers
    RPC->>DB: Update participant score
    DB-->>RT: participants changed
    RT-->>UI: Change event
    UI->>RPC: get_room_snapshot
    RPC-->>UI: Bảng điểm mới
```

### 12.1. Vì sao `FOR UPDATE`?

```sql
select *
from rooms
where code = ...
for update;
```

Hàng phòng được khóa trong transaction để các request submit liên quan cùng deadline/state không chạy qua đoạn kiểm tra nhạy cảm một cách thiếu kiểm soát.

### 12.2. Chống trả lời hai lần

Bảng `answers` có:

```sql
unique(room_id, question_index, user_id)
```

Frontend disable nút sau khi click giúp UX tốt hơn, nhưng unique constraint mới là bảo vệ cuối cùng trước:

- Double click.
- Retry request.
- Hai tab cùng user.
- Gọi API thủ công.

### 12.3. Công thức điểm

- Trả lời sai: `0`.
- Trả lời đúng: tối thiểu `500`.
- Điểm tốc độ: tối đa thêm `500`.

Khái niệm:

```text
total_ms    = thời gian câu hỏi
response_ms = thời gian người chơi đã dùng
speed_ratio = 1 - response_ms / total_ms
points      = 500 + round(500 × speed_ratio)
```

Khoảng điểm đúng là `500–1000`.

## 13. Database model

```mermaid
erDiagram
    AUTH_USERS ||--o{ ROOMS : hosts
    AUTH_USERS ||--o{ PARTICIPANTS : joins
    AUTH_USERS ||--o{ QUESTIONS : creates
    CATEGORIES ||--o{ QUESTIONS : contains
    QUESTIONS ||--o{ QUESTION_OPTIONS : has
    QUIZ_SETS ||--o{ QUIZ_SET_ITEMS : contains
    QUESTIONS ||--o{ QUIZ_SET_ITEMS : selected
    QUIZ_SETS ||--o{ ROOMS : snapshots
    ROOMS ||--o{ PARTICIPANTS : has
    ROOMS ||--o{ ANSWERS : receives
    AUTH_USERS ||--o{ ANSWERS : submits
```

### 13.1. `categories`

Nhóm câu hỏi theo Git, React, Laravel, Deploy… Có `created_by` để phân biệt nội dung hệ thống và nội dung của host.

### 13.2. `questions`

Lưu prompt, level, thời gian và giải thích. Không lưu các lựa chọn trực tiếp trong cùng hàng.

### 13.3. `question_options`

Lưu lựa chọn, vị trí và `is_correct`. Database/RPC kiểm tra mỗi câu có đúng một đáp án đúng.

### 13.4. `quiz_sets`

Metadata của bộ đề: tên, mô tả, public/private, owner.

### 13.5. `quiz_set_items`

Quan hệ nhiều-nhiều giữa bộ đề và câu hỏi, đồng thời lưu `position`.

### 13.6. `rooms`

State aggregate của trận đấu:

- Code.
- Host.
- Bộ đề.
- Snapshot.
- Phase.
- Question index.
- Deadline.

### 13.7. `participants`

Projection bảng xếp hạng:

- Tên.
- Tổng điểm.
- Số câu đúng.
- Thứ tự join để tie-break ổn định.

### 13.8. `answers`

Audit log câu trả lời:

- User chọn đáp án nào.
- Đúng hay sai.
- Response time.
- Điểm được cộng.
- Thời điểm trả lời.

## 14. Authentication: player và host khác nhau thế nào?

### 14.1. Anonymous player

Khi mở app:

```ts
supabase.auth.signInAnonymously();
```

Supabase vẫn tạo một `auth.users.id` thật. Đây không phải user không có danh tính; đây là user có UUID nhưng chưa liên kết email/provider.

Anonymous Auth giúp:

- Không bắt thành viên tạo tài khoản chỉ để chơi 10 phút.
- Vẫn định danh được người chơi trong database.
- Vẫn áp dụng RLS theo `auth.uid()`.

### 14.2. OAuth host

Host đăng nhập:

```ts
supabase.auth.signInWithOAuth({
  provider: "google",
  options: {
    redirectTo: location.origin + location.pathname,
  },
});
```

Hoặc provider `github`.

Host account được dùng cho:

- CRUD nội dung.
- Sở hữu bộ đề.
- Lưu lịch sử phiên.
- Analytics xuyên nhiều phiên.

### 14.3. Lưu ý về anonymous → OAuth

Nếu user tạo phòng bằng anonymous identity rồi sau đó đăng nhập OAuth bằng luồng sign-in mới, `auth.uid()` có thể thay đổi. Lịch sử phòng cũ thuộc anonymous user cũ.

Quy ước vận hành nên là:

1. Host đăng nhập Google/GitHub trước.
2. Sau đó tạo phòng.
3. Player thường không cần đăng nhập provider.

Nếu muốn tự động chuyển ownership, cần thêm flow link identity hoặc RPC transfer ownership có xác thực.

## 15. Row Level Security

### 15.1. Vì sao frontend có anon key mà vẫn an toàn?

`VITE_SUPABASE_ANON_KEY` là public key dành cho client. Nó không phải `service_role` secret.

Quyền không nằm ở việc giấu anon key. Quyền nằm ở:

- JWT của user.
- RLS policies.
- RPC validation.
- Không cấp quyền mutation trực tiếp không cần thiết.

Không bao giờ đưa `service_role` key vào Vercel frontend.

### 15.2. Room membership

Helper:

```sql
is_room_member(room_id)
```

được dùng để chỉ cho thành viên phòng đọc:

- Hàng `rooms` của phòng đó.
- Danh sách `participants` của phòng đó.

### 15.3. Ownership quản trị

Host chỉ được sửa dữ liệu có:

```sql
created_by = auth.uid()
```

Nội dung hệ thống có `created_by is null`:

- Được đọc.
- Có thể đưa vào bộ đề riêng.
- Không được sửa/xóa trực tiếp.

## 16. CRUD quản trị

Frontend gọi các RPC:

| RPC | Tác dụng |
| --- | --- |
| `admin_catalog()` | Lấy category, question, quiz set user được xem |
| `admin_save_category()` | Tạo/cập nhật danh mục |
| `admin_delete_category()` | Xóa danh mục thuộc host |
| `admin_save_question()` | Lưu câu hỏi và options trong một transaction |
| `admin_delete_question()` | Xóa câu hỏi thuộc host |
| `admin_save_quiz_set()` | Lưu metadata và danh sách câu hỏi |
| `admin_delete_quiz_set()` | Xóa bộ đề chưa có lịch sử phụ thuộc |

`require_host_account()` từ chối anonymous user dựa trên JWT claim `is_anonymous`.

## 17. Chọn level, số câu và random

Khi tạo phòng, client gửi:

```ts
{
  p_quiz_set_id: quizSetId,
  p_level: "Trung bình",
  p_question_count: 10,
  p_random: true,
}
```

Server thực hiện theo thứ tự:

1. Kiểm tra host được dùng bộ đề.
2. Join `quiz_set_items → questions → categories`.
3. Lọc level nếu không phải `Tất cả`.
4. Random hoặc giữ `position`.
5. Limit số câu.
6. Build snapshot.
7. Từ chối nếu không có câu phù hợp.

Việc random ở server giúp tất cả người chơi trong phòng nhận cùng thứ tự. Nếu mỗi client tự random, mỗi người sẽ thấy một câu khác nhau.

## 18. CSV import/export

### 18.1. Định dạng

```csv
category,question,level,time_seconds,answer_a,answer_b,answer_c,answer_d,correct_answer,explanation
Git,"git reset --soft làm gì?",Trung bình,20,"Giữ staging","Xóa hết","Tạo revert","Đổi branch",A,"Chỉ di chuyển HEAD."
```

### 18.2. Parser

Parser trong `src/lib/csv.ts` xử lý:

- Dấu phẩy trong quoted cell.
- Dấu quote escape bằng `""`.
- CRLF và LF.
- Dòng trống.

### 18.3. Import

Import chạy tuần tự:

1. Đọc header.
2. Tìm category theo tên.
3. Tạo category nếu chưa có.
4. Convert A/B/C/D thành `is_correct`.
5. Gọi `admin_save_question()` từng dòng.
6. Cập nhật tiến độ UI.

Với file rất lớn, nên nâng cấp sang Edge Function hoặc batch RPC để giảm số network round trip.

## 19. Lịch sử và analytics

### 19.1. Lịch sử phiên

`get_host_history()` tổng hợp:

- Mã phòng.
- Bộ đề.
- Trạng thái.
- Số câu.
- Số người chơi.
- Top player.
- Top score.

Chỉ các phòng có `rooms.host_id = auth.uid()` được trả về.

### 19.2. Analytics

`get_team_analytics()` tính:

- Tổng số phiên.
- Số user khác nhau đã tham gia.
- Response time trung bình.
- Accuracy chung.
- Những câu có accuracy thấp nhất.
- Điểm trung bình theo tuần trong 12 tuần.

Analytics đọc từ `answers` và `rooms.quiz_snapshot`, không phụ thuộc câu hỏi hiện tại còn tồn tại hay đã được chỉnh sửa.

## 20. Code map

```text
src/
├── App.tsx
│   ├── Authentication lifecycle
│   ├── Create/join room
│   ├── Realtime subscription
│   ├── Countdown
│   └── Game UI
├── components/
│   ├── AdminPanel.tsx
│   └── Insights.tsx
├── lib/
│   ├── supabase.ts
│   ├── admin.ts
│   ├── csv.ts
│   └── admin.test.ts
├── types.ts
└── styles.css

supabase/
├── schema.sql
├── HOTFIX_42883.sql
└── migrations/
    └── 002_expand_platform.sql
```

## 21. Hướng dẫn dựng môi trường

### 21.1. Supabase

1. Tạo project.
2. Bật Anonymous Sign-Ins.
3. Chạy `supabase/schema.sql`.
4. Chạy `supabase/migrations/002_expand_platform.sql`.
5. Bật/configure Google và GitHub nếu dùng host login.
6. Kiểm tra Realtime publication có `rooms` và `participants`.

### 21.2. Local frontend

```bash
cp .env.example .env.local
npm install
npm run dev
```

`.env.local`:

```dotenv
VITE_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
VITE_SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_ANON_KEY
```

### 21.3. Vercel

Khai báo cùng hai biến trong:

```text
Project Settings → Environment Variables
```

Sau đó redeploy.

## 22. Kịch bản kiểm thử nhiều người chơi

### 22.1. Test tối thiểu

Mở:

- Chrome thường: Host.
- Chrome Incognito: Player A.
- Firefox hoặc điện thoại: Player B.

Không dùng ba tab cùng một browser profile cho mọi test identity, vì Supabase session được chia sẻ qua local storage.

### 22.2. Checklist

1. Host đăng nhập OAuth.
2. Host tạo phòng 5 câu random.
3. Hai player join cùng code.
4. Host nhìn thấy số player tăng mà không refresh.
5. Host bắt đầu.
6. Ba màn hình thấy cùng prompt.
7. Countdown chênh không quá khoảng 1 giây ở UI.
8. Hai player trả lời gần đồng thời.
9. Bảng điểm cập nhật tự động.
10. Thử double click submit.
11. Thử gọi submit sau deadline.
12. Kiểm tra đáp án đúng không xuất hiện trong Network response trước reveal.
13. Host chuyển câu.
14. Kết thúc và kiểm tra history/analytics.

## 23. Debug realtime

### Triệu chứng: Người mới join nhưng host không thấy

Kiểm tra theo thứ tự:

1. Hàng `participants` có được insert không?
2. `participants` đã được add vào `supabase_realtime` publication chưa?
3. Browser Console có báo channel status lỗi không?
4. RLS có cho host đọc participants của phòng không?
5. Network WebSocket có kết nối tới Supabase không?

### Triệu chứng: Điểm lưu nhưng bảng xếp hạng không tự đổi

Khả năng cao là Realtime publication hoặc subscription filter. Kiểm tra:

```ts
filter: `room_id=eq.${snapshot.room_id}`
```

### Triệu chứng: Một event chạy nhiều lần

Kiểm tra effect cleanup có gọi:

```ts
supabase.removeChannel(channel)
```

và dependency của `useEffect` có làm subscribe lại liên tục không.

### Triệu chứng: Countdown lệch

Phân biệt:

- UI lệch: clock thiết bị hoặc timer throttle.
- Server nhận quá hạn: kiểm tra `phase_ends_at` và `clock_timestamp()`.

Không sửa bằng cách tin thời gian client.

## 24. Debug lỗi phổ biến

### 24.1. SQLSTATE 42883 — `gen_random_bytes(integer)`

Chạy:

```text
supabase/HOTFIX_42883.sql
```

hoặc migration V2 đầy đủ.

### 24.2. `Không tìm thấy bộ đề`

Kiểm tra:

- `quiz_sets.id` còn tồn tại.
- Bộ đề là public hoặc thuộc host hiện tại.
- Frontend không giữ ID cũ sau khi xóa bộ đề.

### 24.3. `Bộ đề không có câu phù hợp với level`

Ví dụ host chọn `Nâng cao`, nhưng bộ đề chỉ có `Cơ bản`. Đây là validation đúng, không phải lỗi hệ thống.

### 24.4. OAuth quay về nhưng vẫn anonymous

Kiểm tra:

- Provider đã enable.
- Client ID/Secret đúng.
- Callback URL đúng Supabase project.
- Vercel domain có trong Redirect URLs.
- Site URL không còn trỏ domain cũ.

### 24.5. `Bạn đã trả lời câu này`

Đây là unique constraint bảo vệ idempotency. UI nên giữ đáp án đã chọn và không retry như một câu mới.

## 25. Security review

### Những điều đã làm

- Không đưa service role key vào frontend.
- Chấm điểm ở RPC.
- Kiểm tra deadline ở database.
- Unique constraint chống trả lời lặp.
- RLS theo room membership và ownership.
- Giấu đáp án khỏi snapshot trước reveal.
- Security definer function đặt `search_path` cố định.
- RPC admin kiểm tra host không phải anonymous.

### Những điều nên bổ sung trước khi mở public lớn

- Rate limiting cho create/join/submit.
- CAPTCHA cho anonymous sign-in nếu bị bot abuse.
- Giới hạn số phòng active của mỗi host.
- Cleanup phòng cũ theo retention policy.
- Audit log thao tác admin.
- Content moderation nếu cho nhiều team tự nhập câu hỏi.
- Chính sách xóa tài khoản và dữ liệu cá nhân.

## 26. Khả năng mở rộng

### 26.1. Tải nhỏ — team nội bộ

Thiết kế hiện tại phù hợp với quiz nội bộ và số lượng người chơi vừa phải.

### 26.2. Khi số người chơi tăng

Mỗi lần `participants` đổi, mọi client gọi lại `get_room_snapshot()`. Với 20 người, cách này đơn giản và ổn. Với hàng nghìn người, nó tạo read amplification:

```text
1 update điểm × 1.000 client = khoảng 1.000 snapshot reads
```

Hướng nâng cấp:

- Broadcast một leaderboard payload đã tính sẵn.
- Chỉ refetch theo debounce.
- Tách leaderboard top N và current player rank.
- Dùng server-side fanout/room service chuyên dụng.
- Partition hoặc archive `answers` theo thời gian.

### 26.3. Presence

Hiện số người trong phòng lấy từ `participants`, nghĩa là số người đã join, không chắc là số người đang online.

Nếu cần online/offline thật:

- Dùng Supabase Presence.
- Track `online_at` và heartbeat.
- Phân biệt `joined players` với `currently connected players`.

## 27. Các quyết định kiến trúc đáng chú ý

| Quyết định | Lý do |
| --- | --- |
| Vercel chỉ host frontend | Đơn giản, CDN tốt, không giữ state trong serverless instance |
| PostgreSQL giữ game state | Có transaction, constraint, persistence |
| Realtime event → refetch snapshot | Một cổng bảo mật và logic response thống nhất |
| Deadline tuyệt đối | Các client có thể nhận event khác thời điểm |
| RPC chấm điểm | Không tin dữ liệu tính toán từ client |
| Snapshot bộ đề | Công bằng, audit được, lịch sử không trôi |
| Anonymous Auth cho player | Join nhanh nhưng vẫn có `auth.uid()` |
| OAuth cho host | Có ownership ổn định cho content/history |
| JSON snapshot + normalized content | Nội dung dễ CRUD, phiên cũ vẫn immutable |

## 28. FAQ

### Realtime có phải hai máy kết nối trực tiếp không?

Không. Hai máy cùng kết nối Supabase. Database/Realtime là trung tâm đồng bộ.

### Nếu một player mất mạng rồi vào lại thì sao?

Session anonymous còn trong local storage thì `join_room()` sẽ upsert lại participant cũ và snapshot hiện tại được tải lại. Nếu xóa storage hoặc đổi browser, hệ thống xem đó là user mới.

### Refresh có mất điểm không?

Không. Điểm nằm trong `participants`, câu trả lời nằm trong `answers`.

### Có cần gửi countdown mỗi giây qua WebSocket không?

Không. Chỉ cần gửi deadline tuyệt đối. Mỗi client render countdown cục bộ, server kiểm tra deadline thật.

### Người chơi có xem đáp án bằng DevTools được không?

Trước reveal, `correct_index` và `explanation` bị xóa khỏi response ở server. Đây là bảo vệ chính. Không nên chỉ ẩn UI.

### Hai người cùng trả lời tại đúng thời điểm hết giờ thì sao?

Database dùng `clock_timestamp()` khi xử lý từng request. Request được xử lý trước deadline được nhận; request xử lý sau deadline bị từ chối.

### Tại sao không dùng polling mỗi giây?

Polling tạo nhiều request ngay cả khi dữ liệu không đổi và có độ trễ bằng chu kỳ polling. Realtime chỉ báo khi state thay đổi; countdown không cần polling.

### Vercel có xử lý realtime không?

Trong kiến trúc này, Vercel phân phối frontend. Supabase giữ WebSocket, Auth, database và RPC.

## 29. Checklist trước production

- [ ] Anonymous Sign-Ins đã bật.
- [ ] Google/GitHub provider và redirect URL đã cấu hình.
- [ ] `schema.sql` và migration V2 chạy thành công.
- [ ] `rooms`, `participants` có trong Realtime publication.
- [ ] Không có service role key trong source/Vercel.
- [ ] RLS đang enabled trên tất cả bảng public.
- [ ] Test host + hai player trên ba session khác nhau.
- [ ] Test submit đồng thời và double submit.
- [ ] Test hết giờ và công bố sớm.
- [ ] Test refresh/reconnect.
- [ ] Test CSV chứa dấu phẩy và quote.
- [ ] Test OAuth trên domain production.
- [ ] Thiết lập retention/cleanup cho phòng và answer cũ.
- [ ] Theo dõi Supabase database, Realtime connections và error logs.

## 30. Kết luận

Ba ý quan trọng nhất để hiểu dự án:

1. **Chơi cùng lúc** vì mọi client cùng thao tác trên một room state trong PostgreSQL.
2. **Realtime** vì Supabase đẩy database change event qua WebSocket, rồi client tải snapshot mới.
3. **Công bằng** vì deadline, đáp án và điểm được quyết định ở server; frontend chỉ hiển thị và gửi lựa chọn.

Khi debug, luôn xác định lỗi thuộc lớp nào:

```text
UI render
→ Supabase Auth/session
→ RPC validation
→ PostgreSQL state/constraint
→ RLS visibility
→ Realtime publication/subscription
```

Đi theo chuỗi này sẽ nhanh hơn việc sửa ngẫu nhiên ở frontend.
