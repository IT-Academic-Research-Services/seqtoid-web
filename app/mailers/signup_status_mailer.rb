# frozen_string_literal: true

# The three export-control signup status emails sent to an applicant. Wording is fixed by the program
# (approved by Tom 2026-12-03); keep it in the views verbatim. Sent only through
# ExportControl::SignupStatusEmails, which applies the on/off switch and records what was sent.
#
# Deliberately carries NO screening detail: no reason, no list, no alert level.
class SignupStatusMailer < ApplicationMailer
  SUBJECTS = {
    approved: "SeqtoID Access Approved",
    pending: "SeqtoID Access Request Received",
    denied: "SeqtoID Access Request Denied",
  }.freeze

  def approved(email)
    mail(to: email, subject: SUBJECTS[:approved])
  end

  def pending(email)
    mail(to: email, subject: SUBJECTS[:pending])
  end

  def denied(email)
    mail(to: email, subject: SUBJECTS[:denied])
  end
end
