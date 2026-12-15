require "rails_helper"

# S-1b: sensitive attachments (goods-receipt invoices, bank-dispute photos,
# sales-import files, expense documents) are streamed only through
# ProtectedFilesController — a signed reference plus, on every request, a
# signed-in user who may see the owning record as its page does.
RSpec.describe "Protected files", type: :request do
  let(:business)  { create(:business) }
  let(:owner)     { create(:user, :owner, business: business) }
  let(:warehouse) { business.warehouses.create!(name: "Main") }
  let(:product)   { business.products.create!(name: "P", sku: "P-1", initial_cost_price: 0) }
  let(:image)     { Rails.root.join("spec/fixtures/files/test_image.png") }

  def token_for(attachment) = ProtectedFilesController.token_for(attachment)

  def invoice_for(biz: business, wh: warehouse, prod: product)
    receipt = biz.goods_receipts.build(warehouse: wh, received_on: Date.current)
    receipt.items.build(product: prod, quantity: 1, unit_cost: 1)
    receipt.save!
    receipt.invoices.attach(io: File.open(image), filename: "invoice.png", content_type: "image/png")
    receipt.invoices.first
  end

  def expense_document
    expense = create(:expense, business: business)
    expense.documents.attach(io: File.open(Rails.root.join("spec/fixtures/files/test_document.pdf")),
                             filename: "receipt.pdf", content_type: "application/pdf")
    expense.documents.first
  end

  it "streams a goods-receipt invoice to a user who may see the receipt, never cached" do
    invoice = invoice_for
    sign_in owner

    get protected_file_path(token_for(invoice))

    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(File.binread(image))
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
  end

  it "streams a preview variant and a download disposition" do
    invoice = invoice_for
    sign_in owner

    get protected_file_path(token_for(invoice), variant: "preview")
    expect(response.media_type).to eq("image/webp")

    get protected_file_path(token_for(invoice), disposition: "attachment")
    expect(response.headers["Content-Disposition"]).to start_with("attachment")
  end

  it "streams an expense document to a user who may see the expense" do
    document = expense_document
    sign_in owner

    get protected_file_path(token_for(document))
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/pdf")
  end

  it "refuses a user who may not see the record" do
    document = expense_document
    sign_in create(:user, business: business)

    get protected_file_path(token_for(document))
    expect(response).not_to have_http_status(:ok)
  end

  it "answers another business's file with 404" do
    other = create(:business)
    foreign = invoice_for(biz: other, wh: other.warehouses.create!(name: "X"),
                          prod: other.products.create!(name: "Q", sku: "Q-1", initial_cost_price: 0))
    sign_in owner

    get protected_file_path(token_for(foreign))
    expect(response).to have_http_status(:not_found)
  end

  it "never serves an attachment that is not on the protected list" do
    user = create(:user, business: business)
    user.profile_photo.attach(io: File.open(image), filename: "me.png", content_type: "image/png")
    sign_in owner

    get protected_file_path(token_for(user.profile_photo.attachment))
    expect(response).to have_http_status(:not_found)
  end

  # One request per example: a rescued 404 does not carry the signed-in test
  # session into a following request.
  it "answers a forged reference with 404" do
    sign_in owner
    get protected_file_path("not-a-token")
    expect(response).to have_http_status(:not_found)
  end

  it "answers a reference signed for another purpose with 404" do
    invoice = invoice_for
    sign_in owner
    other_purpose = Rails.application.message_verifier("protected_file").generate(invoice.id, purpose: "something_else")
    get protected_file_path(other_purpose)
    expect(response).to have_http_status(:not_found)
  end

  it "requires a signed-in user" do
    get protected_file_path(token_for(invoice_for))
    expect(response).to redirect_to(new_user_session_path)
  end

  it "renders the goods receipt page with protected links and no Active Storage URL for the invoice" do
    invoice = invoice_for
    sign_in owner

    get inventory_goods_receipt_path(invoice.record)
    expect(response.body).to include(protected_file_path(token_for(invoice)))
    expect(response.body).not_to include(invoice.blob.signed_id)
  end
end
