import type { SeverityLevel } from "@sentry/browser";
import * as Sentry from "@sentry/browser";
import axios from "axios";

// For more information on Sentry usage see: https://docs.sentry.io/platforms/javascript/usage/

interface LogErrorParams {
  message: string;
  exception?: Error | null;
  details?: {
    [key: string]: any;
  };
  // Sentry level for message-only reports (no Error exception). Sentry.captureMessage defaults to
  // "info", and the beforeSend in index.tsx drops info/log/debug events, so a report that must reach
  // Sentry -- e.g. an upload failure -- passes "error" here.
  level?: SeverityLevel;
}

export const logError = ({
  message,
  exception = null,
  details = {},
  level,
}: LogErrorParams) => {
  // TODO: Should we log the error to the browser? Makes debugging much easier.
  console.error("logError:", message, exception, details);
  if (exception) {
    if (Error.isError(exception)) {
      Sentry.captureException(exception, {
        extra: {
          ...details,
          message,
        },
      });
    } else {
      Sentry.captureMessage(message, {
        level,
        extra: {
          ...details,
          exception: JSON.stringify(exception),
        },
      });
    }
  } else {
    Sentry.captureMessage(message, {
      level,
      extra: details,
    });
  }
};

// A transient client-side network failure -- the browser could not complete the
// request (connection dropped, offline, request aborted/canceled) -- is not an
// application bug. axios rejects these with code ERR_NETWORK / ERR_CANCELED and
// no HTTP response. Callers use this to avoid reporting connectivity blips to
// Sentry as application errors (SMP-1494 / DEV-REACTJS-PROJECT-5).
export const isTransientNetworkError = (error: unknown): boolean =>
  axios.isCancel(error) ||
  (axios.isAxiosError(error) &&
    (error.code === "ERR_NETWORK" || error.code === "ERR_CANCELED"));
