import { runCli } from './cli/index.ts';
import { runDaemon } from './daemon/index.ts';
import { errorMessage } from './shared/errors.ts';

const argv = process.argv.slice(2);

if (argv[0] === '--daemon') {
  try {
    await runDaemon();
  } catch (err) {
    // stderr goes to the daemon log.
    console.error(`[${new Date().toISOString()}] Daemon failed to start: ${errorMessage(err)}`);
    process.exit(1);
  }
} else {
  process.exitCode = await runCli(argv);
}
