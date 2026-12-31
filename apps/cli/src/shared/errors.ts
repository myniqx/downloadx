/** Stable error codes and the process exit code each one maps to. */
export const EXIT_CODES = {
  error: 1,
  usage: 2,
  invalid_value: 2,
  confirmation_required: 2,
  not_found: 3,
  download_failed: 4,
  timeout: 5,
  daemon_mismatch: 6,
} as const;

export type ErrorCode = keyof typeof EXIT_CODES;

/** An expected failure: shown without a stack trace, with a hint on how to go on. */
export class DxError extends Error {
  readonly code: ErrorCode;
  readonly hint: string | undefined;

  constructor(code: ErrorCode, message: string, hint?: string) {
    super(message);
    this.name = 'DxError';
    this.code = code;
    this.hint = hint;
  }
}

export function errorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}
