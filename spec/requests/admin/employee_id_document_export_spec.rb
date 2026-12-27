require "rails_helper"
require "zip"
require "csv"

# POST /admin/users/export_id_documents — National ID photo export. The
# controller only authorizes and hands over to
# Employee::Export::IdDocumentExporter; these specs pin the HTTP contract, the
# dedicated permission, branch scope, the temporary-file cleanup and that the
# data export (CSV / Excel) is unchanged.
RSpec.describe "Admin employee ID document export", type: :request do
  let(:business)  { create(:business) }
  let(:branch_a)  { create(:branch, business: business) }
  let(:branch_b)  { create(:branch, business: business) }
  let(:png)       { file_fixture("test_image.png") }
  let(:storage_dir) { Pathname(Dir.mktmpdir("id-doc-export-request-spec")) }

  let!(:inside) do
    create(:user, business: business, first_name: "Noura", last_name: "Saad", employee_code: "EMP-001").tap do
      create(:shift_assignment, business: business, user: _1, branch: branch_a, effective_from: 1.month.ago.to_date)
      _1.national_id_front.attach(io: File.open(png), filename: "front.png", content_type: "image/png")
      _1.national_id_back.attach(io: File.open(png), filename: "back.png", content_type: "image/png")
    end
  end
  let!(:elsewhere) do
    create(:user, business: business, first_name: "Faisal", last_name: "Omar", employee_code: "EMP-002").tap do
      create(:shift_assignment, business: business, user: _1, branch: branch_b, effective_from: 1.month.ago.to_date)
      _1.national_id_front.attach(io: File.open(png), filename: "front.png", content_type: "image/png")
    end
  end

  before { allow(Employee::Export::IdDocumentExporter).to receive(:storage_dir).and_return(storage_dir) }
  after  { FileUtils.rm_rf(storage_dir) }

  def user_with(*permissions, scope: "all_branches")
    role = business.permission_roles.create!(name: "R-#{SecureRandom.hex(3)}", permissions: permissions.map(&:to_s),
                                              permission_scopes: { "view_employees" => scope })
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  let(:id_photo_permissions) { %i[view_employees export_employees export_employee_identity export_employee_id_documents] }

  def post_documents(types: %w[national_id_front national_id_back], employee_status: "all")
    post export_id_documents_admin_users_path, params: { document_types: types, employee_status: employee_status }
  end

  def zip_names(body)
    Tempfile.create([ "download", ".zip" ], binmode: true) do |file|
      file.write(body)
      file.flush
      Zip::File.open(file.path) { |zip| zip.entries.map { _1.name.dup.force_encoding("UTF-8") } }
    end
  end

  def audits = AuditLog.where(action: "export_employee_id_documents")

  context "when signed out" do
    it "redirects to sign in and exports nothing" do
      post_documents
      expect(response).to redirect_to(new_user_session_path)
      expect(audits).to be_empty
    end
  end

  context "with the data and National ID number export permissions but not export_employee_id_documents" do
    before { sign_in user_with(:view_employees, :export_employees, :export_employee_identity) }

    it "refuses a hand-crafted request — no ZIP, no audit" do
      post_documents
      expect(response).to have_http_status(:redirect)
      expect(response.media_type).not_to eq("application/zip")
      expect(audits).to be_empty
    end

    it "does not offer the Employee Documents section" do
      get admin_users_path
      expect(response.body).to include('data-testid="export-employees"')
      expect(response.body).not_to include('data-testid="export-documents"', "document_types[]")
    end
  end

  context "with export_employee_id_documents" do
    let(:exporter) { user_with(*id_photo_permissions) }

    before { sign_in exporter }

    it "offers the Employee Documents section in the export dialog" do
      get admin_users_path
      expect(response.body).to include('data-testid="export-documents"', 'value="national_id_front"',
                                       'value="national_id_back"', export_id_documents_admin_users_path)
    end

    it "downloads one ZIP attachment, never cached, and deletes its temporary file" do
      post_documents

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/zip")
      expect(response.headers["Content-Disposition"]).to match(/attachment; filename="employee_id_photos_\d{8}_\d{4}\.zip"/)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(zip_names(response.body)).to contain_exactly(
        "EMP-001_Noura_Saad/national_id_front.png", "EMP-001_Noura_Saad/national_id_back.png",
        "EMP-002_Faisal_Omar/national_id_front.png", "export_summary.csv"
      )
      expect(Dir.children(storage_dir)).to be_empty
      expect(audits.count).to eq(1)
    end

    it "never exposes an Active Storage URL or blob key" do
      post_documents
      keys = ActiveStorage::Blob.pluck(:key)
      expect(response.headers.to_h.to_s).not_to include("rails/active_storage", *keys)
      expect(response.body).not_to include("rails/active_storage")
    end

    it "redirects with the reason when nothing is selected or nothing exists" do
      post_documents(types: [])
      expect(response).to redirect_to(admin_users_path)
      expect(flash[:alert]).to eq(I18n.t("admin.users.export.documents.errors.no_document_types"))

      post_documents(types: %w[national_id_back], employee_status: "inactive")
      expect(response).to redirect_to(admin_users_path(status: "inactive"))
      expect(flash[:alert]).to eq(I18n.t("admin.users.export.documents.errors.no_documents"))

      post_documents(types: %w[avatar])
      expect(flash[:alert]).to eq(I18n.t("admin.users.export.documents.errors.invalid_document_types"))
      expect(audits).to be_empty
    end
  end

  context "with a branch-scoped exporter" do
    let(:manager) { user_with(*id_photo_permissions, scope: "selected_branches") }

    before do
      manage_branch!(manager, branch_a)
      sign_in manager
    end

    it "exports only the employees inside the viewer's branch scope" do
      post_documents

      names = zip_names(response.body)
      expect(names).to include("EMP-001_Noura_Saad/national_id_front.png")
      expect(names.join).not_to include("EMP-002", "Faisal")
    end
  end

  context "with a manipulated request from a branch-scoped exporter" do
    let(:manager) { user_with(*id_photo_permissions, scope: "selected_branches") }
    let!(:foreign) do
      other = create(:business)
      create(:user, business: other, first_name: "Foreign", last_name: "Person", employee_code: "EMP-001").tap do
        _1.national_id_front.attach(io: File.open(png), filename: "front.png", content_type: "image/png")
      end
    end

    before do
      manage_branch!(manager, branch_a)
      sign_in manager
    end

    it "ignores injected employee, branch, business and scope parameters" do
      post export_id_documents_admin_users_path, params: {
        document_types: %w[national_id_front], employee_status: "all",
        employee_ids: [ elsewhere.id, foreign.id ], user_ids: [ elsewhere.id ], ids: [ elsewhere.id ],
        branch_id: branch_b.id, branch_ids: [ branch_b.id ], business_id: foreign.business_id,
        scope: "all_branches", view_employees: "all_branches", fields: %w[national_id]
      }

      names = zip_names(response.body)
      expect(names).to contain_exactly("EMP-001_Noura_Saad/national_id_front.png", "export_summary.csv")
      expect(audits.last.metadata).to include("employee_scope" => "selected_branches", "employee_count" => 2)
    end

    it "cannot reach the archive through another HTTP method" do
      expect { get "/admin/users/export_id_documents" }.not_to change(audits, :count)
      expect(response.media_type).not_to eq("application/zip")
    end
  end

  context "with export_employee_id_documents held by a role in another business" do
    it "never exports this business's employees" do
      other = create(:business)
      role  = other.permission_roles.create!(name: "X", permissions: id_photo_permissions.map(&:to_s),
                                             permission_scopes: { "view_employees" => "all_branches" })
      stranger = create(:user, business: other).tap { |u| u.update_column(:permission_role_id, role.id) }
      sign_in stranger

      post_documents
      expect(response).to redirect_to(admin_users_path)
      expect(flash[:alert]).to eq(I18n.t("admin.users.export.documents.errors.no_documents"))
      expect(Dir.children(storage_dir)).to be_empty
    end
  end

  context "when the download is interrupted" do
    before { sign_in user_with(*id_photo_permissions) }

    it "deletes the temporary file when the client goes away mid-stream" do
      allow_any_instance_of(Employee::Export::IdDocumentExporter::Download).to receive(:each_chunk) do |_download, &block|
        block.call("PK")
        raise ActionController::Live::ClientDisconnected, "client disconnected"
      end

      begin
        post_documents
      rescue ActionController::Live::ClientDisconnected
        nil # surfaced or swallowed by Live depending on timing — either way the file must go
      end
      expect(Dir.children(storage_dir)).to be_empty
      expect(audits.count).to eq(1)
    end

    it "deletes the temporary file when streaming fails" do
      allow_any_instance_of(Employee::Export::IdDocumentExporter::Download).to receive(:each_chunk).and_raise(IOError)

      begin
        post_documents
      rescue IOError
        nil
      end
      expect(Dir.children(storage_dir)).to be_empty
    end
  end

  context "for an Arabic-speaking exporter" do
    let(:exporter) { user_with(*id_photo_permissions).tap { _1.update_column(:preferred_locale, "ar") } }

    before do
      inside.update_columns(first_name: "نورة", last_name: "السبيعي")
      sign_in exporter
    end

    it "keeps Arabic folder names (UTF-8 flagged) and writes the summary in Arabic" do
      post_documents

      names = zip_names(response.body)
      expect(names).to include("EMP-001_نورة_السبيعي/national_id_front.png", "EMP-001_نورة_السبيعي/national_id_back.png")
      Tempfile.create([ "download", ".zip" ], binmode: true) do |file|
        file.write(response.body)
        file.flush
        Zip::File.open(file.path) do |zip|
          expect(zip.entries.map(&:gp_flags)).to all(satisfy { (_1 & Zip::Entry::EFS).positive? })
          header = CSV.parse(zip.read("export_summary.csv").force_encoding("UTF-8").delete_prefix("\uFEFF")).first
          expect(header).to eq([ "الرقم الوظيفي", "الاسم الكامل", "المجلد", "الهوية الوطنية – الوجه الأمامي",
                                 "الهوية الوطنية – الوجه الخلفي" ])
        end
      end
      expect(response.headers["Content-Disposition"]).to match(/filename="employee_id_photos_\d{8}_\d{4}\.zip"/)
    end
  end

  # CSRF is off in the test environment; these switch it on. The dialog is one
  # form with two submit buttons (Export -> /admin/users/export, ZIP ->
  # formaction /admin/users/export_id_documents), so its token must be valid
  # for both actions — a per-form token (bound to /admin/users/export) was
  # refused with InvalidAuthenticityToken on the ZIP action.
  context "with CSRF protection on" do
    around do |example|
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = original
    end

    def dialog_token
      get admin_users_path
      form = response.body[%r{<form[^>]*action="/admin/users/export"[^>]*>.*?</form>}m]
      CGI.unescapeHTML(form[/name="authenticity_token" value="([^"]*)"/, 1])
    end

    %w[en ar].each do |locale|
      context "for a #{locale} exporter with the ZIP button" do
        before { sign_in user_with(*id_photo_permissions).tap { _1.update_column(:preferred_locale, locale) } }

        it "accepts the dialog's token on both the ZIP and the data export actions" do
          token = dialog_token

          post export_id_documents_admin_users_path,
               params: { authenticity_token: token, document_types: %w[national_id_front], employee_status: "all" }
          expect(response).to have_http_status(:ok)
          expect(response.media_type).to eq("application/zip")

          post export_admin_users_path,
               params: { authenticity_token: token, fields: %w[full_name], file_format: "xlsx", employee_status: "all" }
          expect(response.media_type).to eq(Employee::Export::XlsxRenderer::CONTENT_TYPE)

          post export_admin_users_path,
               params: { authenticity_token: token, fields: %w[full_name], file_format: "csv", employee_status: "all" }
          expect(response.media_type).to eq("text/csv")
        end

        it "still refuses a missing or forged token — no ZIP, no audit, no temporary file" do
          dialog_token
          [ nil, "forged-token" ].each do |token|
            params = { document_types: %w[national_id_front], employee_status: "all" }
            params[:authenticity_token] = token if token
            post export_id_documents_admin_users_path, params: params
            expect(response.media_type).not_to eq("application/zip")
          end
          expect(audits).to be_empty
          expect(Dir.children(storage_dir)).to be_empty
        end
      end
    end

    context "for an exporter without the ZIP button" do
      before { sign_in user_with(:view_employees, :export_employees) }

      it "keeps the data export working with the dialog's per-form token" do
        post export_admin_users_path,
             params: { authenticity_token: dialog_token, fields: %w[full_name], file_format: "csv", employee_status: "all" }
        expect(response.media_type).to eq("text/csv")
      end
    end
  end

  context "the Employee Data Export (CSV / Excel)" do
    before { sign_in user_with(*id_photo_permissions) }

    it "is unchanged and ignores document types" do
      post export_admin_users_path, params: { fields: %w[full_name], file_format: "csv", employee_status: "all",
                                              document_types: %w[national_id_front] }

      expect(response.media_type).to eq("text/csv")
      expect(AuditLog.where(action: "export_employees").count).to eq(1)
      expect(audits).to be_empty
    end
  end
end
