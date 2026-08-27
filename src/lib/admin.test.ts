import {describe,expect,it} from "vitest";
import {parseCsv} from "./csv";

describe("CSV parser",()=>{
  it("giữ dấu phẩy và dấu ngoặc kép trong ô được quote",()=>{
    expect(parseCsv('question,explanation\r\n"npm, pnpm khác gì?","Dùng ""store"" chung"')).toEqual([
      ["question","explanation"],
      ["npm, pnpm khác gì?",'Dùng "store" chung'],
    ]);
  });

  it("đọc được nhiều dòng và bỏ dòng rỗng",()=>{
    expect(parseCsv("a,b\n1,2\n\n3,4")).toHaveLength(3);
  });
});
