import { useCallback, useEffect, useMemo, useState } from "react";
import type { Session } from "@supabase/supabase-js";
import { ArrowRight, BarChart3, Check, Clock3, Copy, Crown, Gamepad2, Github, History as HistoryIcon, LayoutDashboard, LogIn, LogOut, Medal, Play, RefreshCw, Shuffle, Sparkles, Trophy, Users, X, Zap } from "lucide-react";
import { ensureAnonymousSession, supabase } from "./lib/supabase";
import type { Snapshot } from "./types";
import { loadCatalog, type Catalog } from "./lib/admin";
import AdminPanel from "./components/AdminPanel";
import { AnalyticsPanel, HistoryPanel } from "./components/Insights";

type Screen = "home" | "room" | "admin" | "history" | "analytics";
const cleanCode = (value: string) => value.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 6);
const remainingSeconds = (endsAt: string | null) => endsAt ? Math.max(0, Math.ceil((new Date(endsAt).getTime() - Date.now()) / 1000)) : 0;

export default function App() {
  const [screen, setScreen] = useState<Screen>("home");
  const [code, setCode] = useState("");
  const [name, setName] = useState(localStorage.getItem("quiz-player-name") ?? "");
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
  const [seconds, setSeconds] = useState(0);
  const [selected, setSelected] = useState<number | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [copied, setCopied] = useState(false);
  const [session, setSession] = useState<Session|null>(null);
  const [catalog, setCatalog] = useState<Catalog>({categories:[],questions:[],quiz_sets:[]});
  const [quizSetId, setQuizSetId] = useState("");
  const [level, setLevel] = useState("Tất cả");
  const [questionCount, setQuestionCount] = useState(6);
  const [randomQuestions, setRandomQuestions] = useState(true);
  const [notice, setNotice] = useState("");

  const hostAccount = Boolean(session?.user && !session.user.is_anonymous);
  const reloadCatalog = useCallback(async()=>{const next=await loadCatalog();setCatalog(next);setQuizSetId(current=>current||next.quiz_sets[0]?.id||"")},[]);

  const refresh = useCallback(async (roomCode = code) => {
    if (!roomCode) return;
    const { data, error } = await supabase.rpc("get_room_snapshot", { p_code: roomCode });
    if (error) throw error;
    const next = data as Snapshot;
    setSnapshot(next);
    setSelected(next.selected_index);
    setSeconds(remainingSeconds(next.phase_ends_at));
  }, [code]);

  useEffect(() => {
    ensureAnonymousSession().then(active=>{setSession(active);void reloadCatalog()}).catch(err => setError(err.message));
    const {data}=supabase.auth.onAuthStateChange((_event,next)=>{setSession(next);if(next)void reloadCatalog()});
    const urlCode = cleanCode(new URLSearchParams(location.search).get("room") ?? "");
    if (urlCode) setCode(urlCode);
    return()=>data.subscription.unsubscribe();
  }, [reloadCatalog]);

  useEffect(() => {
    if (!snapshot?.room_id) return;
    const channel = supabase.channel(`room:${snapshot.room_id}`)
      .on("postgres_changes", { event: "*", schema: "public", table: "rooms", filter: `id=eq.${snapshot.room_id}` }, () => refresh())
      .on("postgres_changes", { event: "*", schema: "public", table: "participants", filter: `room_id=eq.${snapshot.room_id}` }, () => refresh())
      .subscribe();
    return () => { void supabase.removeChannel(channel); };
  }, [snapshot?.room_id, refresh]);

  useEffect(() => {
    if (!snapshot?.phase_ends_at || snapshot.phase !== "question") return;
    const timer = window.setInterval(() => {
      const next = remainingSeconds(snapshot.phase_ends_at);
      setSeconds(next);
      if (next === 0) { window.clearInterval(timer); void refresh(); }
    }, 250);
    return () => window.clearInterval(timer);
  }, [snapshot?.phase_ends_at, snapshot?.phase, refresh]);

  async function run(action: () => Promise<void>) {
    setBusy(true); setError("");
    try { await ensureAnonymousSession(); await action(); } catch (err) { setError(err instanceof Error ? err.message : "Có lỗi xảy ra"); }
    finally { setBusy(false); }
  }

  function joinRoom() {
    void run(async () => {
      if (!name.trim()) throw new Error("Hãy nhập tên hiển thị");
      if (code.length !== 6) throw new Error("Mã phòng gồm 6 ký tự");
      const { error } = await supabase.rpc("join_room", { p_code: code, p_name: name.trim() });
      if (error) throw error;
      localStorage.setItem("quiz-player-name", name.trim());
      history.replaceState({}, "", `?room=${code}`);
      await refresh(code); setScreen("room");
    });
  }

  function createRoom() {
    void run(async () => {
      if (!name.trim()) throw new Error("Hãy nhập tên host");
      const { data, error } = await supabase.rpc("create_room", { p_host_name: name.trim(),p_quiz_set_id:quizSetId||null,p_level:level,p_question_count:questionCount,p_random:randomQuestions });
      if (error) throw error;
      const newCode = String(data);
      setCode(newCode); localStorage.setItem("quiz-player-name", name.trim());
      history.replaceState({}, "", `?room=${newCode}`);
      await refresh(newCode); setScreen("room");
    });
  }

  function roomAction(fn: "start_room" | "reveal_answer" | "next_question") {
    void run(async () => { const { error } = await supabase.rpc(fn, { p_code: code }); if (error) throw error; await refresh(); });
  }

  function submitAnswer(index: number) {
    if (snapshot?.phase !== "question" || selected !== null || seconds <= 0) return;
    setSelected(index);
    void run(async () => { const { error } = await supabase.rpc("submit_answer", { p_code: code, p_selected_index: index }); if (error) { setSelected(null); throw error; } await refresh(); });
  }

  function leave() { setScreen("home"); setSnapshot(null); setCode(""); history.replaceState({}, "", location.pathname); }
  async function copyInvite() { await navigator.clipboard.writeText(`${location.origin}${location.pathname}?room=${code}`); setCopied(true); setTimeout(() => setCopied(false), 1500); }
  async function login(provider:"google"|"github"){const {error}=await supabase.auth.signInWithOAuth({provider,options:{redirectTo:location.origin+location.pathname}});if(error)setError(error.message)}
  async function logout(){await supabase.auth.signOut();const active=await ensureAnonymousSession();setSession(active);setScreen("home")}
  function notify(message:string){setNotice(message);window.setTimeout(()=>setNotice(""),3500)}

  const me = useMemo(() => snapshot?.players.find(player => player.id === snapshot.current_player_id), [snapshot]);

  if(screen==="admin"||screen==="history"||screen==="analytics")return <main className="dashboard-shell"><AppHeader screen={screen} navigate={setScreen} hostAccount={hostAccount} email={session?.user.email} login={login} logout={logout}/><div className="dashboard-content">{!hostAccount?<AuthGate login={login}/>:screen==="admin"?<AdminPanel catalog={catalog} reload={reloadCatalog} notify={notify}/>:screen==="history"?<HistoryPanel notify={notify}/>:<AnalyticsPanel notify={notify}/>}</div>{notice&&<div className="toast"><Check/> {notice}</div>}</main>;

  if (screen === "home") return <main className="home-shell">
    <AppHeader screen={screen} navigate={setScreen} hostAccount={hostAccount} email={session?.user.email} login={login} logout={logout}/>
    <section className="home-grid">
      <div className="hero"><span className="eyebrow"><Sparkles/> Kỹ thuật thật · Cạnh tranh vui · Không học vẹt</span><h1>Team giỏi lên.<br/><em>Deploy đỡ run.</em></h1><p>Biến Git, React, PHP, Laravel và những pha production “khó quên” thành trận quiz realtime. Sai ở đây để đừng sai lúc 5 giờ chiều thứ Sáu.</p><div className="feature-row"><span><Clock3/> Đồng bộ giờ server</span><span><Users/> Join đa thiết bị</span><span><Trophy/> Xếp hạng trực tiếp</span></div></div>
      <div className="entry-card"><div className="entry-head"><span><Gamepad2/></span><div><h2>Bắt đầu một trận “đấu trí”</h2><p>Join nhanh hoặc tự tay mở phòng cho team</p></div></div><label>TÊN HIỂN THỊ<input value={name} onChange={e=>setName(e.target.value)} placeholder="Tên mà đồng đội nhận ra" maxLength={24}/></label><div className="join-row"><label>MÃ PHÒNG<input className="code-input" value={code} onChange={e=>setCode(cleanCode(e.target.value))} placeholder="ABC123" maxLength={6}/></label><button className="primary" disabled={busy} onClick={joinRoom}>{busy?<RefreshCw className="spin"/>:<Zap/>} Join ngay</button></div><div className="or"><span/>TẠO PHÒNG MỚI<span/></div><div className="create-settings"><label>BỘ ĐỀ<select value={quizSetId} onChange={e=>setQuizSetId(e.target.value)}>{catalog.quiz_sets.map(set=><option key={set.id} value={set.id}>{set.title} · {set.question_ids.length} câu</option>)}</select></label><div className="setting-row"><label>LEVEL<select value={level} onChange={e=>setLevel(e.target.value)}><option>Tất cả</option><option>Cơ bản</option><option>Trung bình</option><option>Nâng cao</option></select></label><label>SỐ CÂU<input type="number" min="1" max="100" value={questionCount} onChange={e=>setQuestionCount(Number(e.target.value))}/></label></div><label className="shuffle-setting"><input type="checkbox" checked={randomQuestions} onChange={e=>setRandomQuestions(e.target.checked)}/><Shuffle/> Trộn câu hỏi — để không ai học thuộc vị trí</label></div>{error&&<p className="error"><X/> {error}</p>}<button className="secondary create-button" disabled={busy||!quizSetId} onClick={createRoom}><Crown/> Mở phòng & triệu tập đồng đội <ArrowRight/></button><small>Người chơi không cần tài khoản. Host đăng nhập để quản lý nội dung, lịch sử và analytics.</small></div>
    </section>
  </main>;

  if (!snapshot) return <main className="loading"><RefreshCw className="spin"/><p>Đang kết nối phòng…</p></main>;
  const question = snapshot.question;
  const reveal = snapshot.phase === "reveal" || (snapshot.phase === "question" && seconds === 0);
  return <main className="room-shell">
    <header className="room-top"><Brand/><div className="room-code"><span>PHÒNG</span><strong>{code}</strong><button onClick={copyInvite}>{copied?<Check/>:<Copy/>}</button></div><button className="icon-button" onClick={leave}><LogOut/></button></header>
    <div className="room-layout">
      <section className="stage">
        {snapshot.phase === "lobby" && <div className="lobby"><div className="pulse-logo"><Users/></div><span className="eyebrow">PHÒNG ĐANG MỞ</span><h1>Chờ đồng đội tham gia</h1><p>Gửi mã <strong>{code}</strong> hoặc sao chép đường dẫn mời cho team.</p><button className="copy-link" onClick={copyInvite}>{copied?<Check/>:<Copy/>} {copied?"Đã sao chép":"Sao chép link mời"}</button><div className="joined"><span>{snapshot.players.length}</span> người đã sẵn sàng</div>{snapshot.is_host?<button className="primary big" disabled={busy||snapshot.players.length<1} onClick={()=>roomAction("start_room")}><Play/> Bắt đầu phiên</button>:<p className="waiting"><i/> Host sẽ bắt đầu trong ít phút</p>}</div>}

        {(snapshot.phase === "question" || snapshot.phase === "reveal") && question && <div className="question-stage">
          <div className={`timer ${seconds<=5&&!reveal?"danger":""}`} style={{"--progress":`${Math.max(0,(seconds/question.time_seconds)*360)}deg`} as React.CSSProperties}><div><strong>{seconds}</strong><span>GIÂY</span></div></div>
          <div className="question-meta"><span>{question.category}</span><span>CÂU {snapshot.question_index+1}/{snapshot.question_count}</span></div><h1>{question.prompt}</h1>
          <div className="answers">{question.answers.map((answer,index)=>{const correct=reveal&&index===question.correct_index;const wrong=reveal&&selected===index&&!correct;return <button key={answer.text} disabled={selected!==null||reveal||busy} className={`${selected===index?"selected":""} ${correct?"correct":""} ${wrong?"wrong":""}`} onClick={()=>submitAnswer(index)}><span>{String.fromCharCode(65+index)}</span><strong>{answer.text}</strong>{correct&&<Check/>}{wrong&&<X/>}</button>})}</div>
          {selected!==null&&!reveal&&<p className="locked"><Check/> Đã khóa đáp án · Chờ cả team</p>}
          {reveal&&<div className="explanation"><span className={selected===question.correct_index?"good":"bad"}>{selected===question.correct_index?<Check/>:<X/>}</span><div><h3>{selected===question.correct_index?"Chính xác!":"Chưa chính xác"}</h3><p>{question.explanation}</p></div></div>}
          {snapshot.is_host&&<div className="host-actions">{!reveal?<button onClick={()=>roomAction("reveal_answer")}>Công bố sớm</button>:<button className="primary" onClick={()=>roomAction("next_question")}>{snapshot.question_index+1===snapshot.question_count?"Kết thúc & xem kết quả":"Câu tiếp theo"}<ArrowRight/></button>}</div>}
          {!snapshot.is_host&&reveal&&<p className="waiting"><i/> Chờ host chuyển câu tiếp theo</p>}
        </div>}

        {snapshot.phase === "finished" && <div className="finished"><div className="trophy"><Trophy/></div><span className="eyebrow">PHIÊN ĐÃ HOÀN THÀNH</span><h1>Đường đua đã khép lại!</h1><p>{me?`Bạn đạt ${me.score.toLocaleString("vi-VN")} điểm.`:"Cùng xem bảng xếp hạng chung cuộc."}</p>{snapshot.players.slice(0,3).map((player,index)=><div className={`winner winner-${index+1}`} key={player.id}><Medal/><strong>#{index+1}</strong><span>{player.name}<small>{player.correct_count}/{snapshot.question_count} câu đúng</small></span><b>{player.score.toLocaleString("vi-VN")}</b></div>)}{snapshot.is_host&&<button className="primary big" onClick={()=>roomAction("start_room")}><RefreshCw/> Chơi lại</button>}</div>}
        {error&&<p className="error floating"><X/> {error}</p>}
      </section>
      <aside className="leaderboard"><div className="leader-head"><div><span>LIVE</span><h2><Trophy/> Bảng xếp hạng</h2></div><strong><Users/> {snapshot.players.length}</strong></div><div className="player-list">{snapshot.players.map((player,index)=><article key={player.id} className={index<3?`top-${index+1}`:""}><b>{String(index+1).padStart(2,"0")}</b><span className="player-avatar">{player.name.slice(0,1).toUpperCase()}</span><div><strong>{player.name}</strong><small>{player.correct_count} câu đúng</small></div><em>{player.score.toLocaleString("vi-VN")}</em></article>)}</div><p className="sync-note"><i/> Tự động cập nhật trên mọi thiết bị</p></aside>
    </div>
  </main>;
}

function Brand(){return <div className="brand"><span><Zap fill="currentColor"/></span><b>TECH <em>TRIALS</em><small>TEAM ENGINEERING QUIZ</small></b></div>}

function AppHeader({screen,navigate,hostAccount,email,login,logout}:{screen:Screen;navigate:(screen:Screen)=>void;hostAccount:boolean;email?:string;login:(provider:"google"|"github")=>Promise<void>;logout:()=>Promise<void>}){return <header className="topbar app-header"><button className="brand-button" onClick={()=>navigate("home")}><Brand/></button><nav><button className={screen==="home"?"active":""} onClick={()=>navigate("home")}><Gamepad2/> Chơi</button><button className={screen==="admin"?"active":""} onClick={()=>navigate("admin")}><LayoutDashboard/> Quản trị</button><button className={screen==="history"?"active":""} onClick={()=>navigate("history")}><HistoryIcon/> Lịch sử</button><button className={screen==="analytics"?"active":""} onClick={()=>navigate("analytics")}><BarChart3/> Analytics</button></nav><div className="auth-actions">{hostAccount?<><span>{email?.split("@")[0]}</span><button onClick={()=>void logout()}><LogOut/> Đăng xuất</button></>:<><button onClick={()=>void login("google")}><LogIn/> Google</button><button className="github-login" onClick={()=>void login("github")}><Github/> GitHub</button></>}</div></header>}

function AuthGate({login}:{login:(provider:"google"|"github")=>Promise<void>}){return <section className="auth-gate"><div><Crown/></div><span>HOST ZONE</span><h1>Đăng nhập để cầm trịch</h1><p>Người chơi vẫn join ẩn danh. Chỉ host cần tài khoản để quản lý bộ đề, xem lịch sử và đọc vị điểm yếu của team.</p><button className="primary" onClick={()=>void login("google")}><LogIn/> Tiếp tục với Google</button><button className="secondary" onClick={()=>void login("github")}><Github/> Tiếp tục với GitHub</button></section>}
