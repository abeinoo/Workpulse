# Sensitive attachments (S-1b) — those an owning model lists in
# PROTECTED_ATTACHMENTS (today: goods-receipt invoices, bank-dispute photos,
# sales-import files, expense documents) — are served only through this
# authorized action — never through an Active Storage URL, which needs no
# session and does not expire.
#
# The link carries a signed reference to the attachment (unguessable,
# purpose-bound); every request then requires a signed-in user of the record's
# business who may see the record exactly as its own page does (inside its
# policy scope, and the policy's show?). Never cached.
class ProtectedFilesController < ApplicationController
  include ActiveStorage::Streaming

  before_action :authenticate_user!

  PURPOSE = "protected_file".freeze

  # The signed, purpose-bound reference to an attachment used in links.
  def self.token_for(attachment)
    verifier.generate(attachment.id, purpose: PURPOSE)
  end

  def self.attachment_for(token)
    id = verifier.verified(token.to_s, purpose: PURPOSE)
    id && ActiveStorage::Attachment.find_by(id: id)
  end

  def self.verifier = Rails.application.message_verifier(PURPOSE)

  # Which attachments are served here is declared by each owning model
  # (PROTECTED_ATTACHMENTS, e.g. GoodsReceipt's invoices) — this controller names
  # no domain model.
  def self.protected?(attachment)
    klass = attachment.record_type.safe_constantize
    klass.respond_to?(:const_defined?) && klass.const_defined?(:PROTECTED_ATTACHMENTS, false) &&
      klass::PROTECTED_ATTACHMENTS.include?(attachment.name)
  end

  PREVIEW = { resize_to_limit: [ 640, 400 ], format: :webp, saver: { quality: 85 } }.freeze

  def show
    attachment = self.class.attachment_for(params[:token])
    raise ActiveRecord::RecordNotFound unless attachment && self.class.protected?(attachment)

    record = attachment.record
    raise ActiveRecord::RecordNotFound unless record && record.business_id == current_user.business_id
    raise ActiveRecord::RecordNotFound unless policy_scope(record.class).exists?(record.id)

    authorize record, :show?

    response.headers["Cache-Control"]          = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_blob_stream blob_for(attachment), disposition: params[:disposition] == "attachment" ? :attachment : :inline
  end

  private

  def blob_for(attachment)
    return attachment.blob unless params[:variant] == "preview" && attachment.blob.variable?

    processed = attachment.variant(PREVIEW).processed
    processed.respond_to?(:image) && processed.image.attached? ? processed.image.blob : attachment.blob
  end
end
