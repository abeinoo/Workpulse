require "rails_helper"
require "zip"
require "csv"

RSpec.describe Employee::Export::IdDocumentExporter do
  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business, name: "Riyadh Branch") }
  let(:branch_b) { create(:branch, business: business, name: "Jeddah Branch") }
  let!(:owner)   { create(:user, :owner, business: business, first_name: "Owner", last_name: "Person") }

  let(:png) { file_fixture("test_image.png") }
  let(:pdf) { file_fixture("test_document.pdf") }

  let!(:emp_a) do
    create(:user, business: business, first_name: "Ahmed", last_name: "Bahaa", employee_code: "EMP-001",
                  identity_card_number: "1234567890")
      .tap { assign(_1, branch_a) }
      .tap { attach(_1, :national_id_front, png, "image/png") }
      .tap { attach(_1, :national_id_back, pdf, "application/pdf") }
  end
  let!(:emp_b) do
    create(:user, business: business, first_name: "Mohamed", last_name: "Ali", employee_code: "EMP-002")
      .tap { assign(_1, branch_b) }
      .tap { attach(_1, :national_id_front, png, "image/png") }
  end
  let!(:outsider) do
    create(:user, business: create(:business), first_name: "Otto", last_name: "Outsider", employee_code: "EMP-001")
      .tap { attach(_1, :national_id_front, png, "image/png") }
  end

  let(:storage_dir) { Pathname(Dir.mktmpdir("id-doc-export-spec")) }

  before { allow(described_class).to receive(:storage_dir).and_return(storage_dir) }
  after  { FileUtils.rm_rf(storage_dir) }

  def assign(user, branch)
    create(:shift_assignment, business: business, user: user, branch: branch,
                              effective_from: 1.month.ago.to_date, effective_to: nil)
  end

  def attach(user, name, file, content_type)
    user.public_send(name).attach(io: File.open(file), filename: "upload#{File.extname(file)}", content_type: content_type)
  end

  def role_user(*permissions, scopes: {})
    role = business.permission_roles.create!(name: "R-#{SecureRandom.hex(3)}",
                                              permissions: permissions.map(&:to_s), permission_scopes: scopes)
    create(:user, business: business, first_name: "Viewer").tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  let(:all_permissions) { %i[view_employees export_employees export_employee_identity export_employee_id_documents] }

  def export(actor, types = %w[national_id_front national_id_back], status: "all", **options)
    described_class.new(actor_id: actor.id, document_types: types, status: status, **options).call
  end

  # { entry name => bytes } of the archive.
  def archive(result)
    expect(result).to be_ok, "export refused: #{result.error}"
    Zip::File.open(result.record.path) { |zip| zip.entries.to_h { [ _1.name.dup.force_encoding("UTF-8"), _1.get_input_stream.read ] } }
  end

  def summary(entries)
    CSV.parse(entries.fetch("export_summary.csv").force_encoding("UTF-8").delete_prefix("\uFEFF"))
  end

  def audits = AuditLog.where(action: "export_employee_id_documents")

  describe "archive contents" do
    it "writes the front and back photos of every employee into one folder each" do
      result  = export(owner)
      entries = archive(result)

      expect(entries.keys).to contain_exactly(
        "EMP-001_Ahmed_Bahaa/national_id_front.png", "EMP-001_Ahmed_Bahaa/national_id_back.pdf",
        "EMP-002_Mohamed_Ali/national_id_front.png", "export_summary.csv"
      )
      expect(entries["EMP-001_Ahmed_Bahaa/national_id_front.png"]).to eq(png.binread)
      expect(entries["EMP-001_Ahmed_Bahaa/national_id_back.pdf"]).to eq(pdf.binread)
      expect(result.record).to have_attributes(content_type: "application/zip", exported_count: 3,
                                               filename: a_string_matching(/\Aemployee_id_photos_\d{8}_\d{4}\.zip\z/))
    end

    it "exports the front only or the back only" do
      expect(archive(export(owner, %w[national_id_front])).keys)
        .to contain_exactly("EMP-001_Ahmed_Bahaa/national_id_front.png", "EMP-002_Mohamed_Ali/national_id_front.png",
                            "export_summary.csv")
      expect(archive(export(owner, %w[national_id_back])).keys)
        .to contain_exactly("EMP-001_Ahmed_Bahaa/national_id_back.pdf", "export_summary.csv")
    end

    it "keeps employees of another business out" do
      expect(archive(export(owner)).keys.join).not_to include("Outsider")
    end

    it "reads employees in batches without changing the result" do
      expect(archive(export(owner, batch_size: 1)).keys).to eq(archive(export(owner)).keys)
    end

    it "exports only active or inactive employees when asked" do
      emp_b.update_column(:active, false)
      expect(archive(export(owner, status: "active")).keys.join).not_to include("EMP-002")
      expect(archive(export(owner, status: "inactive")).keys.join).not_to include("EMP-001")
    end
  end

  describe "missing documents" do
    it "skips photos that are not attached or whose file is gone, and lists them as missing" do
      ActiveStorage::Blob.service.delete(emp_b.national_id_front.blob.key)

      result  = export(owner)
      entries = archive(result)
      rows    = summary(entries)

      expect(entries.keys).to contain_exactly("EMP-001_Ahmed_Bahaa/national_id_front.png",
                                              "EMP-001_Ahmed_Bahaa/national_id_back.pdf", "export_summary.csv")
      expect(result.record).to have_attributes(exported_count: 2, missing_count: 4, employee_count: 3)

      exported = I18n.t("admin.users.export.documents.summary.exported")
      missing  = I18n.t("admin.users.export.documents.summary.missing")
      expect(rows.first).to eq([ "Employee Code", "Full Name", "Folder", "National ID – Front", "National ID – Back" ])
      expect(rows).to include([ "EMP-001", "Ahmed Bahaa", "EMP-001_Ahmed_Bahaa", exported, exported ],
                              [ "EMP-002", "Mohamed Ali", "EMP-002_Mohamed_Ali", missing, missing ])
      expect(rows.last.first).to eq("Total")
    end

    it "refuses when no selected photo exists — no file, no audit" do
      result = export(owner, %w[national_id_back], status: "inactive")

      expect(result).not_to be_ok
      expect(result.error).to eq("no_documents")
      expect(Dir.children(storage_dir)).to be_empty
      expect(audits).to be_empty
    end
  end

  describe "folder names" do
    it "sanitizes names, keeps Arabic letters (flagged UTF-8), falls back to the id and never repeats a folder" do
      arabic = create(:user, business: business, first_name: "محمد", last_name: "العتيبي", employee_code: "../../etc")
      nocode = create(:user, business: business, first_name: "No/Code", last_name: "..")
                 .tap { _1.update_column(:employee_code, nil) }
      # Distinct codes that sanitize to the same folder name.
      first  = create(:user, business: business, first_name: "Sara", last_name: "Saad", employee_code: "EMP 9")
      twin   = create(:user, business: business, first_name: "Sara", last_name: "Saad", employee_code: "EMP/9")
      [ arabic, nocode, first, twin ].each { attach(_1, :national_id_front, png, "image/png") }

      result = export(owner, %w[national_id_front])
      names  = archive(result).keys

      expect(names).to include("etc_محمد_العتيبي/national_id_front.png", "ID-#{nocode.id}_No_Code/national_id_front.png",
                               "EMP_9_Sara_Saad/national_id_front.png", "EMP_9_Sara_Saad_#{twin.id}/national_id_front.png")
      expect(names).to all(satisfy { !_1.include?("..") && !_1.start_with?("/") })

      flags = Zip::File.open(result.record.path) { |zip| zip.entries.map(&:gp_flags) }
      expect(flags).to all(satisfy { (_1 & Zip::Entry::EFS).positive? })
    end
  end

  describe "access" do
    it "requires export_employee_id_documents on top of the data and National ID export permissions" do
      without = role_user(:view_employees, :export_employees, :export_employee_identity,
                          scopes: { "view_employees" => "all_branches" })

      result = export(without)
      expect(result).not_to be_ok
      expect(result.error).to eq("not_authorized")
      expect(audits).to be_empty
    end

    it "lets a holder with all branches export every visible employee" do
      exporter = role_user(*all_permissions, scopes: { "view_employees" => "all_branches" })
      expect(archive(export(exporter)).keys.join).to include("EMP-001", "EMP-002")
    end

    it "is limited to the employees inside the viewer's branch scope" do
      manager = role_user(*all_permissions)
      manage_branch!(manager, branch_a)

      keys = archive(export(manager)).keys
      expect(keys).to include("EMP-001_Ahmed_Bahaa/national_id_front.png")
      expect(keys.join).not_to include("EMP-002", "Owner", "Outsider")
    end

    it "gives a self-scoped holder only their own documents" do
      viewer = role_user(*all_permissions, scopes: { "view_employees" => "self" })
      viewer.update_columns(employee_code: "SELF-1", last_name: "Self")
      attach(viewer, :national_id_front, png, "image/png")

      expect(archive(export(viewer)).keys).to contain_exactly("SELF-1_Viewer_Self/national_id_front.png",
                                                              "export_summary.csv")
    end

    it "refuses unknown, empty or non-identity document types as a whole" do
      expect(export(owner, %w[national_id_front avatar]).error).to eq("invalid_document_types")
      expect(export(owner, %w[profile_photo]).error).to eq("invalid_document_types")
      expect(export(owner, []).error).to eq("no_document_types")
      expect(export(owner, status: "everyone").error).to eq("invalid_status")
      expect(audits).to be_empty
    end
  end

  describe "audit" do
    it "records one entry with the request and counts, never names, ID numbers, keys or URLs" do
      manager = role_user(*all_permissions)
      manage_branch!(manager, branch_a)

      export(manager, %w[national_id_front national_id_back], status: "active")

      expect(audits.count).to eq(1)
      audit = audits.last
      expect(audit.actor_id).to eq(manager.id)
      expect(audit.auditable).to eq(business)
      expect(audit.created_at).to be_within(1.minute).of(Time.current)
      expect(audit.metadata).to include(
        "status" => "active", "employee_scope" => "selected_branches",
        "document_types" => %w[national_id_front national_id_back],
        # emp_a (both photos) and the manager (in their own scope, no photos).
        "employee_count" => 2, "exported_file_count" => 2, "missing_file_count" => 2,
        "exported_by_type" => { "national_id_front" => 1, "national_id_back" => 1 }
      )
      serialized = audit.metadata.to_json
      blob_keys  = ActiveStorage::Blob.pluck(:key)
      expect(serialized).not_to include("1234567890", "Ahmed", "Bahaa", "EMP-001", "upload", "http", *blob_keys)
    end

    it "hands out no file when the audit entry cannot be written" do
      allow_any_instance_of(described_class).to receive(:log_audit!).and_raise(AuditLoggable::AuditWriteFailed)

      result = export(owner)
      expect(result.error).to eq("audit_failed")
      expect(Dir.children(storage_dir)).to be_empty
    end
  end

  describe "temporary files" do
    it "writes the archive privately (dir 0700, file 0600) under a random name" do
      path = export(owner).record.path

      expect(File.dirname(path)).to eq(storage_dir.to_s)
      expect(File.basename(path)).to match(/\A\h{32}\.zip\z/)
      expect(File.stat(path).mode & 0o777).to eq(0o600)
      expect(File.stat(storage_dir).mode & 0o777).to eq(0o700)
    end

    it "deletes archives older than STALE_AFTER and keeps recent ones" do
      stale = storage_dir.join("stale.zip").tap { FileUtils.touch(_1) }
      File.utime(2.hours.ago.to_time, 2.hours.ago.to_time, stale)
      fresh = export(owner).record.path

      expect(File.exist?(stale)).to be false
      expect(File.exist?(fresh)).to be true
    end

    it "deletes the archive when writing fails" do
      allow(Zip::OutputStream).to receive(:open).and_wrap_original do |original, path, &block|
        original.call(path) { |zip| block.call(zip); raise Zip::Error, "disk full" }
      end

      result = export(owner)
      expect(result.error).to eq("failed")
      expect(Dir.children(storage_dir)).to be_empty
    end

    it "hands the file over in chunks and deletes it on discard" do
      download = export(owner).record
      stub_const("Employee::Export::IdDocumentExporter::CHUNK_SIZE", 64)

      chunks = download.to_enum(:each_chunk).to_a
      expect(chunks.size).to be > 1
      expect(chunks.join).to eq(File.binread(download.path))
      download.discard
      expect(File.exist?(download.path)).to be false
    end
  end
end
