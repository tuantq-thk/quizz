export type Phase = "lobby" | "question" | "reveal" | "finished";
export type Answer = { text: string };
export type Question = { id: string; category: string; level: string; prompt: string; answers: Answer[]; time_seconds: number; correct_index?: number; explanation?: string };
export type Player = { id: string; name: string; score: number; correct_count: number; rank: number };
export type Snapshot = { room_id: string; code: string; phase: Phase; question_index: number; question_count: number; phase_ends_at: string | null; is_host: boolean; current_player_id: string; question: Question | null; selected_index: number | null; players: Player[] };
