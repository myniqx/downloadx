import { homedir } from 'node:os';
import { join } from 'node:path';

import { describe, expect, it } from 'vitest';

import { findCommand, parseArgs } from '../src/cli/args.ts';
import { HANDLERS } from '../src/cli/commands.ts';
import { commandHelp, helpJson, mainHelp } from '../src/cli/help.ts';
import { COMMANDS } from '../src/cli/spec.ts';
import { formatBytes, parseBytes, parseDuration } from '../src/shared/format.ts';
import { SETTINGS } from '../src/shared/settings.ts';

const parse = (cmd: string, ...argv: string[]) => parseArgs(findCommand(cmd), argv);
const URL_A = 'https://example.com/a.bin';

describe('arguments', () => {
  it('accepts positional arguments and the flags older versions required', () => {
    expect(parse('add', URL_A).positionals).toEqual([URL_A]);
    expect(parse('add', '--url', URL_A).value('url')).toBe(URL_A);
    expect(parse('pause', '1', '--id', '#2').values('id')).toEqual(['#2']);
  });

  it('treats camelCase, kebab-case and = as the same option', () => {
    const wanted = { speedLimit: '3mb' };
    expect(parse('add', URL_A, '--speedLimit', '3mb').settings).toEqual(wanted);
    expect(parse('add', URL_A, '--speed-limit', '3mb').settings).toEqual(wanted);
    expect(parse('add', URL_A, '--speedlimit=3mb').settings).toEqual(wanted);
  });

  it('splits headers and metadata into one entry per key', () => {
    const { settings } = parse('add', URL_A, '--headers.X-A', '1', '-H', 'X-B: b: c', '--header.X-C', '3',
      '--metadata', '{"q":"a=b","n":2}', '--metadata', 'tag=x');
    expect(settings).toEqual({
      'headers.X-A': '1', 'headers.X-B': 'b: c', 'headers.X-C': '3',
      'metadata.q': 'a=b', 'metadata.n': '2', 'metadata.tag': 'x',
    });
  });

  it('does not mistake the argument after a switch for its value', () => {
    const args = parse('add', '--journal', URL_A, '--wait', 'https://example.com/b');
    expect(args.settings).toEqual({ journal: 'true' });
    expect(args.positionals).toEqual([URL_A, 'https://example.com/b']);
  });

  it('makes paths absolute', () => {
    expect(parse('add', URL_A, '--targetPath', '~/x').settings['targetPath']).toBe(join(homedir(), 'x'));
    expect(parse('add', URL_A, '--targetPath', 'x').settings['targetPath']).toBe(join(process.cwd(), 'x'));
  });

  it.each([
    [['add', URL_A, '--speedLimt', '3mb'], "Unknown option '--speedLimt'", "Did you mean '--speedLimit'?"],
    [['add', URL_A, '--maxParallel', '3'], "Unknown option '--maxParallel'", undefined],
    [['add', URL_A, '--speedLimit'], 'requires a value', undefined],
    [['add', URL_A, '--speedLimit', 'fast'], "Invalid size 'fast'", undefined],
    [['add', URL_A, '--chunkMode', 'x'], 'one of auto, single', undefined],
    [['add', URL_A, '--filename', '../x'], 'contains a directory', undefined],
    [['status', '1', '2'], "Unexpected argument '2'", undefined],
    [['list', '--json=1'], 'does not take a value', undefined],
    [['pasue', '1'], "Unknown command 'pasue'", "Did you mean 'pause'?"],
  ])('rejects %j', (argv, message, hint) => {
    const [cmd, ...rest] = argv as [string, ...string[]];
    let error: unknown;
    try {
      parse(cmd, ...rest);
    } catch (err) {
      error = err;
    }
    expect(error).toMatchObject({ message: expect.stringContaining(message) as string });
    if (hint !== undefined) expect(error).toMatchObject({ hint });
  });
});

describe('values', () => {
  it('sizes are binary in both directions', () => {
    expect([parseBytes('0'), parseBytes('500kb'), parseBytes('1.5 GB'), parseBytes('2MiB')]).toEqual([
      0, 512_000, 1_610_612_736, 2_097_152,
    ]);
    expect(formatBytes(parseBytes('3mb'))).toBe('3.0 MB');
  });

  it('durations take a unit, and can insist on it', () => {
    expect([parseDuration('500'), parseDuration('1.5s'), parseDuration('2h')]).toEqual([500, 1500, 7_200_000]);
    expect(() => parseDuration('60', true)).toThrow("Invalid duration '60'");
  });
});

describe('help', () => {
  it('covers every command and setting, and every command has a handler', () => {
    const text = mainHelp();
    for (const c of COMMANDS) {
      expect(text).toContain(`  ${c.name}`);
      expect(commandHelp(c)).toContain('Examples:');
      expect(HANDLERS[c.name], c.name).toBeTypeOf('function');
    }
    for (const s of SETTINGS) {
      expect(text).toContain(s.name);
      expect(commandHelp(findCommand('set'))).toContain(s.name);
    }
    expect(helpJson()).toMatchObject({ exitCodes: { 0: 'success', 3: 'no such download' } });
  });

  it('shows only examples that parse', () => {
    for (const c of COMMANDS) {
      for (const example of c.examples) {
        const words = example.match(/"[^"]*"|\S+/g)!.map((w) => w.replaceAll('"', ''));
        expect(() => parseArgs(findCommand(words[1]!), words.slice(2)), example).not.toThrow();
      }
    }
  });
});
