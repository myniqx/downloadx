import { VERSION } from '../constants.ts';
import { DxError, errorMessage, EXIT_CODES } from '../shared/errors.ts';
import { findCommand, parseArgs } from './args.ts';
import { HANDLERS } from './commands.ts';
import { commandHelp, mainHelp } from './help.ts';

function reportError(err: unknown, json: boolean): number {
  const code = err instanceof DxError ? err.code : 'error';
  const hint = err instanceof DxError ? err.hint : undefined;
  const message = errorMessage(err);
  if (json) console.error(JSON.stringify({ error: { code, message, ...(hint === undefined ? {} : { hint }) } }));
  else console.error(`error: ${message}${hint === undefined ? '' : `\nhint: ${hint}`}`);
  return EXIT_CODES[code];
}

/** Runs one command and returns the process exit code. */
export async function runCli(argv: string[]): Promise<number> {
  const [name, ...rest] = argv;
  try {
    if (name === undefined || name === '--help' || name === '-h') {
      console.log(mainHelp());
      return 0;
    }
    if (name === '--version' || name === '-v') {
      console.log(VERSION);
      return 0;
    }
    const spec = findCommand(name);
    if (rest.includes('--help') || rest.includes('-h')) {
      console.log(commandHelp(spec));
      return 0;
    }
    const args = parseArgs(spec, rest);
    await HANDLERS[spec.name]!({ spec, args, json: args.has('json') });
    return 0;
  } catch (err) {
    // The arguments may be what failed to parse, so look at the raw ones.
    return reportError(err, argv.includes('--json'));
  }
}
