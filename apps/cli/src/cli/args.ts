import { homedir } from 'node:os';
import { join, resolve } from 'node:path';

import { DxError } from '../shared/errors.ts';
import { findSetting, normalizeName, parseSetting, type SettingDef } from '../shared/settings.ts';
import { COMMANDS, COMMON_FLAGS, type CommandSpec, type FlagSpec } from './spec.ts';

export interface ParsedArgs {
  positionals: string[];
  /** Settings as raw text, maps split into one `name.key` entry per key. */
  settings: Record<string, string>;
  has: (flag: string) => boolean;
  /** Last value of a flag. */
  value: (flag: string) => string | undefined;
  values: (flag: string) => string[];
}

export function findCommand(name: string): CommandSpec {
  const spec = COMMANDS.find((c) => c.name === name || c.aliases?.includes(name) === true);
  if (spec !== undefined) return spec;
  const near = closest(name, COMMANDS.flatMap((c) => [c.name, ...(c.aliases ?? [])]));
  throw new DxError(
    'usage',
    `Unknown command '${name}'`,
    near === undefined ? "Run 'downloadx help'" : `Did you mean '${near}'?`,
  );
}

export function parseArgs(spec: CommandSpec, argv: string[]): ParsedArgs {
  const positionals: string[] = [];
  const settings: Record<string, string> = {};
  const flags = new Map<string, string[]>();
  let i = 0;

  const takeValue = (shown: string, inline: string | undefined): string => {
    if (inline !== undefined) return inline;
    const next = argv[i];
    if (next === undefined || next.startsWith('--')) {
      throw new DxError('usage', `${shown} requires a value`, `If it starts with '--', write ${shown}=<value>`);
    }
    i += 1;
    return next;
  };

  while (i < argv.length) {
    const arg = argv[i]!;
    i += 1;
    if (arg === '--') {
      positionals.push(...argv.slice(i));
      break;
    }
    if (!arg.startsWith('-') || arg === '-') {
      positionals.push(arg);
      continue;
    }
    const eq = arg.startsWith('--') ? arg.indexOf('=') : -1;
    const shown = eq === -1 ? arg : arg.slice(0, eq);
    const inline = eq === -1 ? undefined : arg.slice(eq + 1);
    // As in curl; -h is help.
    const name = shown === '-H' ? 'headers' : shown.replace(/^--?/, '');

    const flag = findFlag(spec, name);
    if (flag !== undefined) {
      if (flag.value === undefined && inline !== undefined) {
        throw new DxError('usage', `${shown} does not take a value`);
      }
      const value = flag.value === undefined ? '' : takeValue(shown, inline);
      flags.set(flag.name, [...(flags.get(flag.name) ?? []), value]);
      continue;
    }

    const dot = name.indexOf('.');
    const def = findSetting(dot === -1 ? name : name.slice(0, dot), spec.settings ?? []);
    if (def === undefined) throw unknownFlag(spec, shown);
    const subKey = dot === -1 ? undefined : name.slice(dot + 1);
    if (subKey !== undefined && def.type !== 'map') throw unknownFlag(spec, shown);
    const isBareSwitch =
      def.type === 'boolean' && inline === undefined && !/^(true|false|null)$/.test(argv[i] ?? '');
    const raw = isBareSwitch ? 'true' : takeValue(shown, inline);
    Object.assign(settings, normalizeSetting(def, raw, subKey));
  }

  if (positionals.length > spec.maxArgs) {
    throw new DxError('usage', `Unexpected argument '${positionals[spec.maxArgs]}'`, usageLine(spec));
  }
  return {
    positionals,
    settings,
    has: (f) => flags.has(f),
    value: (f) => flags.get(f)?.at(-1),
    values: (f) => flags.get(f) ?? [],
  };
}

/** Checks the value early and makes it independent of the caller's directory. */
export function normalizeSetting(
  def: SettingDef,
  raw: string,
  subKey?: string,
): Record<string, string> {
  const value = parseSetting(def, raw, subKey);
  if (def.type === 'path') return { [def.name]: value === null ? raw : resolvePath(raw) };
  if (def.type !== 'map' || value === null) return { [def.name]: raw };
  return Object.fromEntries(
    Object.entries(value as Record<string, string | null>).map(([k, v]) => [
      `${def.name}.${k}`,
      v ?? 'null',
    ]),
  );
}

/** The daemon runs in another directory, so relative paths end here. */
export function resolvePath(path: string): string {
  if (path === '~') return homedir();
  return path.startsWith('~/') ? join(homedir(), path.slice(2)) : resolve(path);
}

export function usageLine(spec: CommandSpec): string {
  return `Usage: downloadx ${spec.name}${spec.args === '' ? '' : ` ${spec.args}`}`;
}

function findFlag(spec: CommandSpec, name: string): FlagSpec | undefined {
  const wanted = normalizeName(name);
  return [...spec.flags, ...COMMON_FLAGS].find(
    (f) => normalizeName(f.name) === wanted || f.aliases?.includes(name) === true,
  );
}

function unknownFlag(spec: CommandSpec, shown: string): DxError {
  const names = [...spec.flags, ...COMMON_FLAGS, ...(spec.settings ?? [])].map((f) => `--${f.name}`);
  const near = closest(shown, names);
  return new DxError(
    'usage',
    `Unknown option '${shown}' for '${spec.name}'`,
    near === undefined ? `Run 'downloadx help ${spec.name}'` : `Did you mean '${near}'?`,
  );
}

function closest(input: string, options: string[]): string | undefined {
  let best: { option: string; distance: number } | undefined;
  for (const option of options) {
    const distance = editDistance(input.toLowerCase(), option.toLowerCase());
    if (best === undefined || distance < best.distance) best = { option, distance };
  }
  const limit = Math.min(input.length - 1, Math.max(2, Math.floor(input.length / 3)));
  return best !== undefined && best.distance <= limit ? best.option : undefined;
}

function editDistance(a: string, b: string): number {
  let row = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i += 1) {
    const next = [i];
    for (let j = 1; j <= b.length; j += 1) {
      const substituted = row[j - 1]! + (a[i - 1] === b[j - 1] ? 0 : 1);
      next.push(Math.min(row[j]! + 1, next[j - 1]! + 1, substituted));
    }
    row = next;
  }
  return row[b.length]!;
}
