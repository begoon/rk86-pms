// Bare 8080 with the monitor calls trapped: a keyboard queue, a text output,
// a tape kept in an array and a log of the INTE output (EI/DI) in CPU ticks.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { I8080 } from "./rk86/i8080.ts";

const MONITOR = join(import.meta.dir, "rk86/mon32.bin");

/** Radio-86RK CPU clock: 16 MHz / 9. */
export const CPU_HZ = 16e6 / 9;

export interface Edge {
  tick: number;
  level: number;
  /** address of the EI or DI */
  pc: number;
}

export class Machine {
  memory = new Uint8Array(0x10000);
  tape: number[] = [];
  output = "";
  edges: Edge[] = [];
  ticks = 0;
  /** writes to the 8257 mode register */
  dmaModes: number[] = [];
  /** called before every instruction */
  onInstruction?: (pc: number) => void;
  cpu: I8080;
  private keys: number[] = [];
  private tapePosition = 0;
  private level = 0;
  private emptyPolls = 0;

  constructor(image: Uint8Array) {
    const memory = this.memory;
    memory.set(readFileSync(MONITOR).subarray(0, 2048), 0xf800);
    memory.set(image, 0);
    this.cpu = new I8080({
      memory: {
        read: (address: number) => memory[address & 0xffff],
        write: (address: number, value: number) => {
          address &= 0xffff;
          if (address === 0xe008) this.dmaModes.push(value);
          else if (address < 0x8000) memory[address] = value;
          else throw new Error(`write to ${address.toString(16)}`);
        },
      },
      io: {
        input: () => 0xff,
        output: () => {},
        interrupt: (iff: number) => {
          if (iff === this.level) return;
          this.level = iff;
          const pc = this.cpu.pc - 1;
          this.edges.push({ tick: this.ticks, level: iff, pc });
        },
      },
    } as unknown as ConstructorParameters<typeof I8080>[0]);
    this.cpu.sp = 0x76cf; // the monitor's stack, start uses it
    this.cpu.jump(0);
    this.run();
  }

  word(address: number): number {
    return this.memory[address] | (this.memory[address + 1] << 8);
  }

  rewind() {
    this.tapePosition = 0;
  }

  private readTape(): number {
    if (this.cpu.a() === 0xff)
      while (this.tape[this.tapePosition++] !== 0xe6)
        if (this.tapePosition > this.tape.length) throw new Error("no sync");
    if (this.tapePosition >= this.tape.length) throw new Error("end of tape");
    return this.tape[this.tapePosition++];
  }

  /** Runs until the program waits for a key and there is none. */
  private run(limit = 4e8) {
    const { cpu } = this;
    this.emptyPolls = 0;
    for (let count = 0; count < limit; count++) {
      switch (cpu.pc) {
        case 0xf803:
          if (!this.keys.length) return;
          cpu.set_a(this.keys.shift()!);
          break;
        case 0xf812:
          // The program also polls after every printed character and drops the
          // key, so a key is offered only in the input loop.
          if (++this.emptyPolls < 4) cpu.set_a(0);
          else if (this.keys.length) {
            this.emptyPolls = 0;
            cpu.set_a(0xff);
          } else return;
          break;
        case 0xf806:
          cpu.set_a(this.readTape());
          break;
        case 0xf80c:
          this.tape.push(cpu.c());
          break;
        case 0xf809:
          this.emptyPolls = 0;
          this.output += String.fromCharCode(cpu.c());
          break;
        case 0xf82d:
          break;
        default:
          if (cpu.pc >= 0xf800)
            throw new Error(`monitor call ${cpu.pc.toString(16)}`);
          this.onInstruction?.(cpu.pc);
          this.ticks += cpu.instruction();
          continue;
      }
      cpu.pc = cpu.ret();
    }
    throw new Error("instruction limit");
  }

  /** Presses the keys and returns what the program printed. */
  type(text: string): string {
    this.output = "";
    for (const char of text) this.keys.push(char.charCodeAt(0));
    this.run();
    return this.output.replace(/\r/g, "");
  }

  /** Types a line and returns the answer without the echo and the prompt. */
  line(text: string): string {
    return this.type(text + "\r")
      .replace(text, "")
      .replace(/\n[>+]$/, "")
      .trim();
  }

  /** Types a score, one line after another. */
  score(text: string) {
    for (const line of text.split("\n")) {
      if (!line.trim()) continue;
      const answer = this.line(line.trimEnd());
      if (answer) throw new Error(`${line}: ${answer}`);
    }
  }
}
