require "zip"
require "csv"

module Employee
  module Export
    # National ID photo export (admin/users#export_id_documents): one ZIP of the
    # selected ID photos (front / back) of the employees the actor sees on the
    # Employees page, one folder per employee ("<code>_<name>/").
    #
    # * Access: UserPolicy#export_id_documents? (export_employee_id_documents,
    #   which needs export_employee_identity and export_employees).
    # * Rows: UserPolicy::Scope — the page's own business and employee scope —
    #   narrowed by status, exactly as the data export (Exporter).
    # * Files: the stored User#national_id_front / #national_id_back
    #   attachments — no copy is kept anywhere else. Each blob is streamed into
    #   the archive chunk by chunk; employees are read in batches. A photo that
    #   is not attached, or whose file is missing from storage, is skipped and
    #   listed as missing in export_summary.csv inside the archive.
    # * Temporary file: written under storage_dir (mode 0700, file 0600) with a
    #   random name. The caller streams it (Download#each_chunk) and deletes it
    #   (Download#discard) when the response ends, sent or not; on any failure
    #   it is deleted here; files left over (a process that died mid-response)
    #   are deleted after STALE_AFTER by the next export.
    # * Audit: one "export_employee_id_documents" entry on the business with
    #   the request parameters and file counts — never names, ID numbers, file
    #   names, URLs or contents. Fail-closed (log_audit!): without the entry the
    #   file is deleted and nothing is handed out.
    class IdDocumentExporter
      include AuditLoggable

      Result   = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }
      Download = Struct.new(:path, :filename, :content_type, :employee_count,
                            :exported_count, :missing_count, keyword_init: true) do
        # The archive in CHUNK_SIZE pieces — never read into memory whole.
        def each_chunk
          File.open(path, "rb") do |file|
            while (chunk = file.read(IdDocumentExporter::CHUNK_SIZE))
              yield chunk
            end
          end
        end

        def discard = FileUtils.rm_f(path)
      end

      DOCUMENT_TYPES = %w[national_id_front national_id_back].freeze
      STATUSES       = Exporter::STATUSES
      AUDIT_ACTION   = "export_employee_id_documents".freeze
      CONTENT_TYPE   = "application/zip".freeze
      BATCH_SIZE     = 200
      SUMMARY_FILE   = "export_summary.csv".freeze
      STALE_AFTER    = 1.hour
      # Attachable::DOCUMENT_CONTENT_TYPES — the only types the attachments accept.
      EXTENSIONS     = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp",
                         "application/pdf" => "pdf" }.freeze
      NAME_LIMIT     = 60
      CHUNK_SIZE     = 64.kilobytes # Download#each_chunk

      class << self
        def storage_dir = Rails.root.join("tmp", "id_document_exports")

        # Deletes archives older than STALE_AFTER (never handed out, or left by
        # a process that died before the response closed).
        def sweep_stale!(now: Time.current)
          Dir.glob(storage_dir.join("*.zip").to_s).each do |path|
            File.delete(path) if File.mtime(path) < now - STALE_AFTER
          rescue Errno::ENOENT
            next
          end
        end
      end

      def initialize(actor_id:, document_types:, status:, batch_size: BATCH_SIZE)
        @actor_id       = actor_id
        @document_types = Array(document_types).map(&:to_s)
        @status         = status.to_s
        @batch_size     = batch_size
      end

      def call
        actor = User.find(@actor_id)
        raise Refused, "not_authorized" unless UserPolicy.new(actor, User).export_id_documents?

        types = resolve_types!
        raise Refused, "invalid_status" unless STATUSES.include?(@status)

        self.class.sweep_stale!
        ids   = employee_ids(actor)
        path  = create_private_file
        stats = write_archive(path, actor, ids, types)
        raise Refused, "no_documents" if stats[:exported].zero?

        log_audit!(actor: actor, auditable: actor.business, action: AUDIT_ACTION,
                   metadata: audit_metadata(actor, types, ids.size, stats))

        handed_over = true
        Result.new(ok: true, record: Download.new(path: path, filename: filename(actor), content_type: CONTENT_TYPE,
                                                  employee_count: ids.size, exported_count: stats[:exported],
                                                  missing_count: stats[:missing]))
      rescue Refused => e
        Result.new(ok: false, error: e.message)
      rescue AuditLoggable::AuditWriteFailed
        Result.new(ok: false, error: "audit_failed")
      rescue Zip::Error, SystemCallError, IOError, ActiveStorage::Error => e
        Rails.error.report(e, handled: true, context: { service: self.class.name })
        Result.new(ok: false, error: "failed")
      ensure
        FileUtils.rm_f(path) if path && !handed_over
      end

      private

      def resolve_types!
        raise Refused, "no_document_types" if @document_types.empty?
        raise Refused, "invalid_document_types" unless (@document_types - DOCUMENT_TYPES).empty?

        DOCUMENT_TYPES & @document_types # catalogue order, no repeats
      end

      def employee_ids(actor)
        scope = UserPolicy::Scope.new(actor, User).resolve.where(business_id: actor.business_id)
        scope = scope.where(active: true)  if @status == "active"
        scope = scope.where(active: false) if @status == "inactive"
        scope.order(:first_name, :last_name, :id).pluck(:id)
      end

      def create_private_file
        dir = self.class.storage_dir
        FileUtils.mkdir_p(dir, mode: 0o700)
        File.chmod(0o700, dir)
        path = dir.join("#{SecureRandom.hex(16)}.zip").to_s
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600, &:close)
        path
      end

      def write_archive(path, actor, ids, types)
        stats   = { exported: 0, missing: 0, by_type: types.index_with { 0 } }
        summary = []
        folders = Set.new

        Zip::OutputStream.open(path) do |zip|
          ids.each_slice(@batch_size) do |batch_ids|
            employees = User.where(business_id: actor.business_id, id: batch_ids)
                            .includes(types.to_h { |type| [ :"#{type}_attachment", :blob ] })
                            .index_by(&:id)
            batch_ids.each do |id|
              employee = employees[id] or next
              folder   = folder_name(employee, folders)
              outcomes = types.index_with do |type|
                exported = write_document(zip, folder, type, employee.public_send(type))
                exported ? stats[:by_type][type] += 1 : stats[:missing] += 1
                exported
              end
              stats[:exported] += outcomes.count { |_, exported| exported }
              summary << [ employee, folder, outcomes ]
            end
          end

          write_summary(zip, types, summary, stats)
        end
        stats
      end

      # Streams one stored file into "<folder>/<type>.<ext>"; false when it is
      # not attached or its file is missing from storage. The entry is opened
      # on the first chunk, so a missing file leaves nothing behind; a failure
      # after data was written aborts the export (ActiveStorage::Error).
      def write_document(zip, folder, type, attachment)
        return false unless attachment.attached?

        blob    = attachment.blob
        started = false
        blob.download do |chunk|
          unless started
            put_entry(zip, "#{folder}/#{type}.#{extension(blob)}")
            started = true
          end
          zip.write(chunk)
        end
        put_entry(zip, "#{folder}/#{type}.#{extension(blob)}") unless started # an empty file
        true
      rescue ActiveStorage::FileNotFoundError
        raise ActiveStorage::Error, "storage file vanished mid-stream" if started

        false
      end

      # UTF-8 entry names (Arabic employee names) flagged as such, so archive
      # tools on every platform show them correctly; set per entry, not through
      # the process-wide Zip.unicode_names.
      def put_entry(zip, name)
        entry = Zip::Entry.new("", name)
        entry.gp_flags |= Zip::Entry::EFS
        zip.put_next_entry(entry)
      end

      def extension(blob)
        EXTENSIONS[blob.content_type] || blob.filename.extension_without_delimiter.to_s.downcase.gsub(/[^a-z0-9]/, "").presence || "bin"
      end

      # "<employee code>_<name>", both reduced to letters, digits and "-" (no
      # path separators or dots, so no entry can leave its folder). An employee
      # without a code uses "ID-<id>"; a name already taken gets "_<id>" (then
      # "_<id>_2", … should even that be taken).
      def folder_name(employee, taken)
        code      = sanitize(employee.employee_code).presence || "ID-#{employee.id}"
        base      = [ code, sanitize(employee.full_name).presence ].compact.join("_")
        candidate = base
        suffix    = 1
        while taken.include?(candidate.downcase)
          candidate = suffix == 1 ? "#{base}_#{employee.id}" : "#{base}_#{employee.id}_#{suffix}"
          suffix += 1
        end
        taken << candidate.downcase
        candidate
      end

      def sanitize(value)
        value.to_s.unicode_normalize(:nfkc)
             .gsub(/[^\p{L}\p{M}\p{N}-]+/, "_").squeeze("_").gsub(/\A[_-]+|[_-]+\z/, "")
             .first(NAME_LIMIT)
      end

      def write_summary(zip, types, summary, stats)
        scope = "admin.users.export.documents"
        exported = I18n.t("#{scope}.summary.exported")
        missing  = I18n.t("#{scope}.summary.missing")
        text     = ->(value) { CellSanitizer.text(value) }

        csv = CSV.generate do |out|
          out << [ I18n.t("#{scope}.summary.employee_code"), I18n.t("#{scope}.summary.full_name"),
                   I18n.t("#{scope}.summary.folder"), *types.map { I18n.t("#{scope}.types.#{_1}") } ]
          summary.each do |employee, folder, outcomes|
            out << [ text.(employee.employee_code), text.(employee.full_name), text.(folder),
                     *types.map { outcomes[_1] ? exported : missing } ]
          end
          out << [ I18n.t("#{scope}.summary.total"), nil, nil,
                   *types.map { "#{exported}: #{stats[:by_type][_1]} / #{missing}: #{summary.size - stats[:by_type][_1]}" } ]
        end

        put_entry(zip, SUMMARY_FILE)
        zip.write("\uFEFF#{csv}") # BOM: Excel opens Arabic text as UTF-8
      end

      # Request parameters and counts only — never employee data.
      def audit_metadata(actor, types, employee_count, stats)
        {
          status:             @status,
          employee_scope:     actor.owner? ? "owner" : actor.scope_for(:view_employees),
          document_types:     types,
          employee_count:     employee_count,
          exported_file_count: stats[:exported],
          missing_file_count: stats[:missing],
          exported_by_type:   stats[:by_type],
          locale:             I18n.locale.to_s
        }
      end

      def filename(actor)
        zone = actor.business.timezone_object || Time.zone
        "employee_id_photos_#{Time.current.in_time_zone(zone).strftime('%Y%m%d_%H%M')}.zip"
      end
    end
  end
end
