import React, { useEffect, useState } from "react";
import { getUploadAllowance, UploadAllowance } from "~/api/upload";
import ExternalLink from "~/components/ui/controls/ExternalLink";
import { CONTACT_US_LINK } from "~/components/utils/documentationLinks";
import cs from "../../review_step.scss";

// The uploader's upload type -> the server's weekly-limit channel (WeeklySampleUploadLimit).
const CHANNEL_BY_UPLOAD_TYPE: Record<string, string> = {
  local: "web",
  remote: "s3",
  basespace: "basespace",
};

// How a channel's allowance is described. S3 and BaseSpace share the CLI's allowance unless they
// have a limit of their own, so say so -- otherwise "1000 left" looks wrong after a CLI upload.
const allowanceLabel = (channel: string, allowance: UploadAllowance) => {
  if (channel === "web") return "with the web uploader";
  const ownLimit = allowance.limits[channel] != null;
  if (ownLimit)
    return channel === "s3" ? "by S3 import" : "by BaseSpace import";
  return "with the SeqtoID CLI, S3 import and BaseSpace import combined";
};

const plural = (n: number) => (n === 1 ? "sample" : "samples");

// The CLI's instructions page, also linked from the upload page header.
const CLI_INSTRUCTIONS_LINK = "/cli_user_instructions";

// The channels whose uploads count against the same allowance as channel's (mirrors
// WeeklySampleUploadLimit#bucket_for on the server).
const sharedChannels = (channel: string, allowance: UploadAllowance) => {
  const bucket =
    (channel === "s3" || channel === "basespace") &&
    allowance.limits[channel] == null
      ? "cli"
      : channel;
  return {
    bucket,
    channels: ["cli", "web", "s3", "basespace"].filter(
      c =>
        c === bucket ||
        (bucket === "cli" &&
          (c === "s3" || c === "basespace") &&
          allowance.limits[c] == null),
    ),
  };
};

// How much of the allowance that binds channel is used, and its size: the channel's own (or shared)
// weekly limit, or the all-methods total when that leaves less room.
export const allowanceUsage = (
  channel: string,
  allowance: UploadAllowance,
): { used: number; limit: number; total: boolean } => {
  const { bucket, channels } = sharedChannels(channel, allowance);
  const bucketLimit = allowance.limits[bucket];
  const bucketUsed = channels.reduce(
    (sum, c) => sum + (allowance.used[c] ?? 0),
    0,
  );
  const totalLimit = allowance.limits.total;
  const totalUsed = allowance.used.total ?? 0;
  if (
    totalLimit != null &&
    (bucketLimit == null || totalLimit - totalUsed < bucketLimit - bucketUsed)
  ) {
    return { used: totalUsed, limit: totalLimit, total: true };
  }
  return { used: bucketUsed, limit: bucketLimit ?? 0, total: false };
};

// "on Sunday, November 1 at 12:00 AM Pacific" -- the week resets at midnight Pacific.
export const formatAllowanceReset = (resetsAt: string) => {
  const date = new Date(resetsAt);
  if (Number.isNaN(date.getTime())) return "at the start of next week";
  const day = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Los_Angeles",
    weekday: "long",
    month: "long",
    day: "numeric",
  }).format(date);
  const time = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Los_Angeles",
    hour: "numeric",
    minute: "2-digit",
  }).format(date);
  return `on ${day} at ${time} Pacific`;
};

interface UploadAllowanceNoticeProps {
  uploadType: string;
  sampleCount: number;
  // Tells the review step whether this upload is over the allowance, so it can hold back
  // "Start Upload".
  onExceededChange: (exceeded: boolean) => void;
}

// Shows the user's remaining weekly upload allowance for this upload method before they start,
// and explains (and blocks) an upload that would go over it. Fail-open: if the allowance cannot be
// loaded, or this method has no limit, nothing is shown and nothing is blocked -- the server
// still enforces the limit and the upload modal shows its reason.
export const UploadAllowanceNotice = ({
  uploadType,
  sampleCount,
  onExceededChange,
}: UploadAllowanceNoticeProps) => {
  const [allowance, setAllowance] = useState<UploadAllowance | null>(null);

  useEffect(() => {
    let cancelled = false;
    getUploadAllowance()
      .then(result => {
        if (!cancelled) setAllowance(result);
      })
      .catch(() => {
        // Fail-open; see above.
      });
    return () => {
      cancelled = true;
    };
  }, []);

  const channel = CHANNEL_BY_UPLOAD_TYPE[uploadType];
  const remaining =
    allowance && channel ? allowance.remaining?.[channel] : undefined;
  const limited =
    allowance != null && !allowance.unlimited && remaining != null;
  const exceeded = limited && sampleCount > (remaining as number);

  useEffect(() => {
    onExceededChange(exceeded);
  }, [exceeded, onExceededChange]);

  if (!limited || !allowance) return null;

  const left = remaining as number;
  const resets = formatAllowanceReset(allowance.resets_at);
  const { used, limit, total } = allowanceUsage(channel, allowance);
  const label = total
    ? "across all upload methods"
    : allowanceLabel(channel, allowance);
  // The web uploader and the CLI have separate allowances, so point web users who are short at the
  // CLI when it has room for the whole upload.
  const cliLeft = allowance.remaining?.cli;
  const suggestCli =
    channel === "web" && cliLeft != null && cliLeft >= sampleCount;

  const usedSoFar = `You have uploaded ${used} of your ${limit} ${plural(
    limit,
  )} this week ${label}`;

  if (exceeded) {
    return (
      <div className={cs.allowanceExceeded} role="alert">
        {usedSoFar}, so you can upload {left} more before the limit resets{" "}
        {resets}. This upload has {sampleCount} {plural(sampleCount)}: remove
        some, or upload the rest after the reset.
        {suggestCli && (
          <>
            {" "}
            The SeqtoID CLI has its own weekly allowance ({cliLeft} left), so
            you can upload all {sampleCount} with it now.{" "}
            <ExternalLink href={CLI_INSTRUCTIONS_LINK}>
              View CLI instructions
            </ExternalLink>
            .
          </>
        )}{" "}
        <ExternalLink href={CONTACT_US_LINK}>Contact us</ExternalLink> if you
        need a higher limit.
      </div>
    );
  }

  return (
    <div className={cs.allowance}>
      {usedSoFar}, so you can upload {left} more. The limit resets {resets}.
    </div>
  );
};
