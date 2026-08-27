import { supabase } from "./supabase";
import { parseCsv } from "./csv";

export type Category={id:string;name:string;color:string;created_by:string|null};
export type AdminAnswer={text:string;is_correct:boolean};
export type AdminQuestion={id:string;category_id:string;prompt:string;level:string;time_seconds:number;explanation:string;editable:boolean;answers:AdminAnswer[]};
export type QuizSet={id:string;title:string;description:string;is_public:boolean;editable:boolean;question_ids:string[]};
export type Catalog={categories:Category[];questions:AdminQuestion[];quiz_sets:QuizSet[]};

export async function loadCatalog(){const {data,error}=await supabase.rpc("admin_catalog");if(error)throw error;return data as Catalog}
export async function saveCategory(id:string|null,name:string,color:string){const {data,error}=await supabase.rpc("admin_save_category",{p_id:id,p_name:name,p_color:color});if(error)throw error;return data as string}
export async function deleteCategory(id:string){const {error}=await supabase.rpc("admin_delete_category",{p_id:id});if(error)throw error}
export async function saveQuestion(question:Omit<AdminQuestion,"editable">){const {data,error}=await supabase.rpc("admin_save_question",{p_id:question.id||null,p_category_id:question.category_id,p_prompt:question.prompt,p_level:question.level,p_time_seconds:question.time_seconds,p_explanation:question.explanation,p_answers:question.answers});if(error)throw error;return data as string}
export async function deleteQuestion(id:string){const {error}=await supabase.rpc("admin_delete_question",{p_id:id});if(error)throw error}
export async function saveQuizSet(set:Omit<QuizSet,"editable">){const {data,error}=await supabase.rpc("admin_save_quiz_set",{p_id:set.id||null,p_title:set.title,p_description:set.description,p_question_ids:set.question_ids,p_is_public:set.is_public});if(error)throw error;return data as string}
export async function deleteQuizSet(id:string){const {error}=await supabase.rpc("admin_delete_quiz_set",{p_id:id});if(error)throw error}

function quote(value:unknown){const text=String(value??"");return `"${text.replaceAll('"','""')}"`}
export function exportQuestions(catalog:Catalog){
  const header=["category","question","level","time_seconds","answer_a","answer_b","answer_c","answer_d","correct_answer","explanation"];
  const rows=catalog.questions.map(q=>{const correct=q.answers.findIndex(a=>a.is_correct);return [catalog.categories.find(c=>c.id===q.category_id)?.name??"",q.prompt,q.level,q.time_seconds,...[0,1,2,3].map(i=>q.answers[i]?.text??""),String.fromCharCode(65+correct),q.explanation]});
  const blob=new Blob([[header,...rows].map(row=>row.map(quote).join(",")).join("\n")],{type:"text/csv;charset=utf-8"});
  const url=URL.createObjectURL(blob);const link=document.createElement("a");link.href=url;link.download=`quiz-arena-questions-${new Date().toISOString().slice(0,10)}.csv`;link.click();URL.revokeObjectURL(url);
}
export async function importQuestions(file:File,catalog:Catalog,onProgress:(done:number,total:number)=>void){
  const rows=parseCsv(await file.text());const header=rows.shift()?.map(x=>x.trim())??[];const get=(row:string[],key:string)=>row[header.indexOf(key)]?.trim()??"";const categoryMap=new Map(catalog.categories.map(c=>[c.name.toLowerCase(),c.id]));let done=0;
  for(const row of rows){const categoryName=get(row,"category")||"Chưa phân loại";let categoryId=categoryMap.get(categoryName.toLowerCase());if(!categoryId){categoryId=await saveCategory(null,categoryName,"#6946ff");categoryMap.set(categoryName.toLowerCase(),categoryId)}const correct=Math.max(0,"ABCD".indexOf(get(row,"correct_answer").toUpperCase()));await saveQuestion({id:"",category_id:categoryId,prompt:get(row,"question"),level:get(row,"level")||"Cơ bản",time_seconds:Number(get(row,"time_seconds"))||20,explanation:get(row,"explanation")||"Chưa có giải thích.",answers:["answer_a","answer_b","answer_c","answer_d"].map((key,index)=>({text:get(row,key),is_correct:index===correct}))});done++;onProgress(done,rows.length)}return done
}
