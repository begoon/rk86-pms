import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { asm } from "asm8080";
import { CPU_HZ, Machine } from "./machine";

const ROOT = join(import.meta.dir, "..");
const source = readFileSync(join(ROOT, "src/pms.asm"), "utf8");
const file = readFileSync(join(ROOT, "original/PMS.PKI"));
const original = new Uint8Array(file.subarray(5, 5 + 0x1240));

const SCALE = readFileSync(join(ROOT, "scores/scale.txt"), "utf8");
const CHORDS = readFileSync(join(ROOT, "scores/chords.txt"), "utf8");

function assemble(text: string): Uint8Array {
  const sections = asm(text);
  expect(sections.length).toBe(1);
  return new Uint8Array(sections[0].data);
}

/** Address of a label in the original, from the "label: ; code" order. */
function address(label: string): number {
  const marked = source.replace(/^ +end$/m, `  dw ${label}\n  end`);
  const image = assemble(marked);
  return image[image.length - 2] | (image[image.length - 1] << 8);
}

function load(score: string): Machine {
  const machine = new Machine(original);
  machine.score(score);
  return machine;
}

/** Pulse frequencies of one voice, by the address of its EI. */
function frequencies(machine: Machine, ei: number): number[] {
  const rises = machine.edges.filter((edge) => edge.level && edge.pc === ei);
  return rises.slice(1).map((e, i) => CPU_HZ / (e.tick - rises[i].tick));
}

function median(values: number[]): number {
  return values.toSorted((a, b) => a - b)[values.length >> 1];
}

test("the source assembles into the original", () => {
  expect(assemble(source)).toEqual(original);
});

test("editor: insert, replace, delete, list, renumber", () => {
  const machine = load("0010 PA\n0030 M1 *Q1\n0020 /TEXT");
  expect(machine.line("L")).toBe("0010 PA\n0020 /TEXT\n0030 M1 *Q1");
  machine.line("0020 NQ=40");
  machine.line("D10"); // no space - no operand, nothing is deleted
  expect(machine.line("L")).toStartWith("0010 PA");
  machine.line("D 10");
  expect(machine.line("L")).toBe("0020 NQ=40\n0030 M1 *Q1");
  machine.line("0040 M2 *Q2");
  machine.line("D 20 30");
  expect(machine.line("L")).toBe("0040 M2 *Q2");
  expect(machine.type("A\r")).toEndWith("+");
  machine.type(" M3 *Q3\r");
  expect(machine.line("L")).toBe("0040 M2 *Q2\n0050 M3 *Q3");
});

test("tape: write, verify, read back", () => {
  const machine = load(SCALE);
  machine.type("W\r");
  machine.type("Y ");
  expect(machine.output).not.toContain("o{ibka");
  const tape = machine.tape;
  expect(tape.indexOf(0xe6)).toBe(0x280);

  const other = new Machine(original);
  other.tape = tape;
  other.line("G");
  expect(other.line("L")).toBe(SCALE.trim());

  other.tape = tape.with(-1, tape.at(-1)! ^ 0x40);
  other.rewind();
  expect(other.line("G")).toContain("o{ibka ~teniq");
});

test("a compile error shows the place and opens the line editor", () => {
  // *G is how the magazine prints the example; G is not a note length
  const machine = load(SCALE.replace("*Q", "*G"));
  const answer = machine.type("S\r");
  expect(answer).toContain("o{ibka {estnadcateri~nogo nomera");
  expect(answer).toContain("0030 M1 V1 *\xbf0123456$6543210");
  expect(answer).toContain("redaktirowanie stroki");
});

test("object code: descriptors and chords", () => {
  const machine = load("0010 NQ=45\n0020 PA\n0030 M1 V1 *Q5 V3@I0");
  machine.line("S");
  const start = machine.word(address("object_start"));
  expect(start).toBe(machine.word(address("file_end")) + 1);
  // offset, tempo_scale, tempo; the first P has closed an empty part
  const descriptor = [...machine.memory.slice(start, start + 4)];
  expect(descriptor).toEqual([113, 0, 4, 0x45]);
  const code = start + 113;
  expect([...machine.memory.slice(code, code + 9)]).toEqual([
    ...[0x18, 38, 0xff, 64], // 1/8: la, silence, do
    ...[0x18, 38, 0xff, 0xff], // the first voice goes on alone
    0xff,
  ]);
});

test("length modifiers, articulation, accidentals, key, clefs", () => {
  const machine = load(
    "0010 K1# NQ=45\n0020 PA\n0030 M1 V1 *Q.3Q:3,I3'3%\"33# V2 ^+1 Q-1",
  );
  machine.line("S");
  const at = machine.word(address("object_start")) + 113;
  const chords: number[][] = [];
  for (let i = at; machine.memory[i] !== 0xff; i += 4)
    chords.push([...machine.memory.slice(i, i + 3)]);
  // the second voice holds do for a quarter, then is silent
  expect(chords.map(([length, first]) => [length, first])).toEqual([
    [48, 45], // the rest of the first note after the second voice ended
    [24, 45], // K1#: fa is fa#; a dotted quarter is 72
    [16, 45], // a triplet is 32: 16 + 16 of staccato
    [16, 0xff],
    [23, 45],
    [1, 0xff],
    [22, 48], // % - natural
    [2, 0xff],
    [24, 48], // and it lasts until the end of the measure
    [24, 45],
  ]);
  expect(chords[0][2]).toBe(64);
  expect(chords[1][2]).toBe(0xff);
});

test("one pass of tone_loop takes 144 ticks, a pulse adds 11", () => {
  const machine = load(CHORDS);
  const loop = address("tone_loop");
  const passes = new Map<number, number>();
  let previous = 0;
  machine.onInstruction = (pc) => {
    if (pc !== loop) return;
    const ticks = machine.ticks - previous;
    passes.set(ticks, (passes.get(ticks) ?? 0) + 1);
    previous = machine.ticks;
  };
  machine.line("R");
  for (const pulses of [0, 1, 2, 3])
    expect(passes.get(144 + 11 * pulses)).toBeGreaterThan(0);
  const [most] = [...passes].toSorted((a, b) => b[1] - a[1]);
  expect(most[0]).toBe(144);
});

test("pulses of the three voices are 21 ticks and never overlap", () => {
  const machine = load(CHORDS);
  machine.line("R");
  const { edges } = machine;
  const voices = new Set<number>();
  for (let i = 0; i < edges.length; i += 2) {
    expect(edges[i].level).toBe(1);
    expect(edges[i + 1].level).toBe(0);
    expect(edges[i + 1].tick - edges[i].tick).toBe(21);
    voices.add(edges[i].pc);
  }
  expect(voices.size).toBe(3);
  expect(machine.dmaModes).toEqual([0x80]);
});

test("the voices of a chord sound at their own pitch", () => {
  // la, mi and do: periods 38, 51 and 64 passes
  const machine = load("0010 NQ=45\n0020 PA\n0030 M1 V1 *Q5 V2 *2 V3 *0");
  machine.line("R");
  const jumps = ["tone_jump1", "tone_jump2", "tone_jump3"].map(address);
  [38, 51, 64].forEach((period, i) => {
    const measured = median(frequencies(machine, jumps[i] + 3));
    // pulses of the other voices lengthen the passes by a few ticks
    expect(measured).toBeLessThanOrEqual(CPU_HZ / (144 * period) + 0.01);
    expect(measured).toBeGreaterThan((CPU_HZ / (144 * period)) * 0.99);
  });
});

test("P plays the old code only when A is the last part declared", () => {
  const compile = address("compile");
  const compiles = (score: string, edit = "") => {
    const machine = load(score);
    machine.line("S");
    if (edit) machine.line(edit);
    let count = 0;
    machine.onInstruction = (pc) => {
      if (pc === compile) count++;
    };
    const before = machine.edges.length;
    machine.line("P");
    expect(machine.edges.length).toBeGreaterThan(before);
    return count;
  };
  const one = "0010 NS=45\n0020 PA\n0030 M1 *S012";
  expect(compiles(one)).toBe(0);
  expect(compiles(one, "0030 M1 *S777")).toBe(0);
  expect(compiles(one, "0030 M1 *S7777")).toBe(1);
  expect(compiles(one + "\n0040 PB\n0050 M2 *S3")).toBe(1);
});

// A zero byte goes in front of routines that nothing falls into. Everything
// after it moves, so an address left as a number breaks the program.
function shift(text: string, first: number, step: number) {
  const lines = text.split("\n");
  const result: string[] = [];
  let last = "";
  let places = 0;
  let pads = 0;
  for (const [i, line] of lines.entries()) {
    const header = line.startsWith(";---") && !lines[i - 1]?.startsWith(";");
    if (header && /^(jmp .*|ret|pchl)$/.test(last)) {
      if (places >= first && (places - first) % step === 0) {
        result.push("  db 0");
        pads++;
      }
      places++;
      last = "";
    }
    result.push(line);
    const code = line
      .replace(/;.*/, "")
      .replace(/^[@\w]+:/, "")
      .trim();
    if (code) last = code;
  }
  return { text: result.join("\n"), pads };
}

/** Everything the program does in a session, without absolute times. */
function session(image: Uint8Array) {
  const machine = new Machine(image);
  const screen: string[] = [];
  screen.push(machine.type("M\r"));
  machine.score(CHORDS);
  for (const command of ["L", "L 40 60", "V", "S", "R", "P", "W"])
    screen.push(machine.type(command + "\r"));
  screen.push(machine.type("Y "));
  // the editor: right twice, insert, left, delete, done
  screen.push(machine.type("E 20\r"), machine.type("\x18\x18\x09X\x08\x04\r"));
  screen.push(machine.type("0070 PB G\r"), machine.type("S\r"));
  screen.push(machine.type("\r"), machine.type("D 10 9999\r"));
  screen.push(machine.type("L\r"), machine.type("R\r"));
  screen.push(machine.type("E 10\r"), machine.type("X\r"));
  machine.rewind();
  screen.push(machine.type("G\r"), machine.type("L\r"));
  const [start] = machine.edges;
  const pulses = machine.edges.map(({ tick, level }) => [
    tick - start.tick,
    level,
  ]);
  return { screen, pulses: Bun.hash(JSON.stringify(pulses)), tape: machine.tape };
}

test("the same session with every routine moved", () => {
  const expected = session(original);
  expect(expected.screen.join("")).toContain("o{ibka");
  for (const [first, step] of [
    [0, 1],
    [0, 2],
    [1, 2],
    [2, 3],
  ]) {
    const { text, pads } = shift(source, first, step);
    expect(pads).toBeGreaterThan(20);
    const image = assemble(text);
    expect(image.length).toBe(original.length + pads);
    expect(session(image)).toEqual(expected);
  }
});
