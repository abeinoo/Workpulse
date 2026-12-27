require "rails_helper"

# The one Employee Add Requests list (consolidated 2026-12-25): manager
# requests, self-service join requests and invite-link requests together, each
# workflow's rows through its own policy scope.
RSpec.describe "Employee Add Requests: the unified list", type: :request do
  let(:business) { registration_business(name: "Gedo") }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:manager_request) { create(:employee_data_request, business: business, full_name: "سارة محمود علي") }
  let!(:changes_request) { create(:employee_data_request, business: business, full_name: "هبة سامي فؤاد", status: "changes_requested") }
  let!(:join_request) do
    seed_job_titles(business)
    directory_request_for(business)
  end
  let!(:link_request) do
    RegistrationRequest.create!(business: business, registration_link: registration_link_for(business, actor: owner),
                                first_name: "Mona", last_name: "Ali", phone_number: "+201012345678",
                                contact_digest: Verification.digest_destination("+201012345678"),
                                verified_channel: "sms", contact_verified_at: Time.current, expires_at: 30.days.from_now)
  end
  let!(:expired_link_request) do
    RegistrationRequest.create!(business: business, registration_link: link_request.registration_link, status: "expired",
                                first_name: "Old", last_name: "Applicant", phone_number: "+201055555555",
                                contact_digest: Verification.digest_destination("+201055555555"),
                                verified_channel: "sms", contact_verified_at: 40.days.ago, expires_at: 10.days.ago)
  end

  it "covers exactly the registration workflow's sources" do
    expect(EmployeeDataRequests::UnifiedList::REGISTRATION_SOURCES).to match_array(RegistrationRequest::SOURCES)
  end

  def page = Nokogiri::HTML(response.body)
  def row_ids = page.css("tbody tr[data-testid]").map { _1["data-testid"] }
  def count_for(status) = page.at_css(%([data-testid="status-count-#{status}"] .stat-card__value))&.text&.to_i
  def tab_count(source) = page.at_css(%([data-testid="source-tab-#{source}"] .edr-sources__count))&.text&.to_i

  describe "for a reviewer who may see every workflow" do
    before { sign_in owner }

    it "lists all three sources, each row labelled with its source and linked to its own review page" do
      get employee_data_requests_path

      expect(response).to have_http_status(:ok)
      expect(row_ids).to contain_exactly("edr-row-#{manager_request.id}", "edr-row-#{changes_request.id}",
                                         "join-row-#{join_request.id}", "join-row-#{link_request.id}",
                                         "join-row-#{expired_link_request.id}")
      sources = page.css('tbody [data-testid="request-source"]').map { _1["data-source"] }
      expect(sources.tally).to eq("manager" => 2, "directory" => 1, "link" => 2)
      expect(page.at_css(%(a[href="#{employee_data_requests_join_request_path(join_request)}"]))).to be_present
      expect(page.at_css(%(a[href="#{employee_data_request_path(manager_request)}"]))).to be_present
      # The applicant sent a join request: no submitter account.
      expect(page.at_css(%([data-testid="join-row-#{join_request.id}"])).text)
        .to include(I18n.t("employee_data_requests.index.submitted_by_applicant"))
    end

    it "puts pending requests of both workflows first" do
      get employee_data_requests_path
      pending = [ "edr-row-#{manager_request.id}", "join-row-#{join_request.id}", "join-row-#{link_request.id}" ]
      expect(row_ids.first(3)).to match_array(pending)
      expect(row_ids.fourth).to eq("edr-row-#{changes_request.id}")
    end

    it "counts per source, and per status within the selected source" do
      get employee_data_requests_path
      expect(page.css('[data-testid="source-tabs"] a').map { _1["data-testid"] })
        .to eq(%w[source-tab-all source-tab-manager source-tab-directory source-tab-link])
      expect([ tab_count("all"), tab_count("manager"), tab_count("directory"), tab_count("link") ]).to eq([ 5, 2, 1, 2 ])
      expect(%w[pending_review changes_requested approved rejected expired].map { count_for(_1) }).to eq([ 3, 1, 0, 0, 1 ])

      get employee_data_requests_path(source: "link")
      expect(row_ids).to contain_exactly("join-row-#{link_request.id}", "join-row-#{expired_link_request.id}")
      # Only the statuses an invite-link request can have.
      expect(%w[pending_review approved rejected expired].map { count_for(_1) }).to eq([ 1, 0, 0, 1 ])
      expect(count_for("changes_requested")).to be_nil
      # The tabs themselves never change with the selection.
      expect(tab_count("all")).to eq(5)

      get employee_data_requests_path(source: "manager")
      expect(count_for("expired")).to be_nil
      expect(count_for("changes_requested")).to eq(1)
    end

    it "filters by status across the workflows that have it" do
      get employee_data_requests_path(status: "pending_review")
      expect(row_ids).to contain_exactly("edr-row-#{manager_request.id}", "join-row-#{join_request.id}", "join-row-#{link_request.id}")

      get employee_data_requests_path(status: "expired")
      expect(row_ids).to eq([ "join-row-#{expired_link_request.id}" ])

      get employee_data_requests_path(status: "changes_requested", source: "directory")
      expect(row_ids).to be_empty
    end

    it "leaves only manager requests when filtering by submitter" do
      get employee_data_requests_path(submitted_by_id: manager_request.submitted_by_id)
      expect(row_ids).to eq([ "edr-row-#{manager_request.id}" ])
    end

    it "filters both workflows by submission date" do
      join_request.update_columns(created_at: 3.days.ago)
      manager_request.update_columns(created_at: 3.days.ago)
      day = 3.days.ago.to_date.iso8601
      get employee_data_requests_path(date_from: day, date_to: day)
      expect(row_ids).to contain_exactly("edr-row-#{manager_request.id}", "join-row-#{join_request.id}")
    end

    it "pages across both workflows without losing or repeating a row" do
      stub_const("EmployeeDataRequestsController::PER_PAGE", 2)
      seen = (1..3).flat_map { |n| get(employee_data_requests_path(page: n)) && row_ids }
      expect(seen.size).to eq(5)
      expect(seen.uniq.size).to eq(5)
    end

    it "offers review on an open join request and opens the invite link page" do
      get employee_data_requests_path
      action = page.at_css(%([data-testid="join-row-#{join_request.id}"] .td-actions a))
      expect(action.text).to eq(I18n.t("employee_data_requests.index.review"))
      expect(page.at_css(%(a[data-testid="registration-link"][href="#{admin_registration_link_path}"]))).to be_present
      expired_action = page.at_css(%([data-testid="join-row-#{expired_link_request.id}"] .td-actions a))
      expect(expired_action.text).to eq(I18n.t("employee_data_requests.index.view"))
    end

    it "marks the one Employee Add Requests entry active on a join request's page and the invite link page" do
      [ employee_data_requests_join_request_path(join_request), admin_registration_link_path ].each do |path|
        get path
        expect(page.css(".ws__rail a.is-active").map { _1["href"] }).to eq([ employee_data_requests_path ]), path
        expect(response.body).not_to include("/admin/registration_requests")
      end
    end
  end

  describe "for viewers a workflow's policy limits" do
    it "never shows join or invite-link requests to a reviewer without an all-branches scope (TQ-3)" do
      sign_in registration_reviewer(business, scope: "selected_branches")
      get employee_data_requests_path(source: "directory")
      expect(response).to have_http_status(:ok)
      expect(row_ids.grep(/join-row/)).to be_empty
      expect(page.at_css('[data-testid="source-tabs"]')).to be_nil
      expect(count_for("expired")).to be_nil
      expect(page.at_css('[data-testid="registration-link"]')).to be_nil
    end

    it "shows a requester only their own manager requests" do
      role = create(:permission_role, business: business, permissions: %w[create_employee_requests view_employee_requests])
      requester = create(:user, business: business, permission_role: role)
      own = create(:employee_data_request, business: business, submitted_by: requester)
      sign_in requester
      get employee_data_requests_path
      expect(row_ids).to eq([ "edr-row-#{own.id}" ])
      expect(count_for("pending_review")).to eq(1)
    end

    it "hides the invite link page from a reviewer who may not approve" do
      role = create(:permission_role, business: business, permissions: %w[view_employee_requests view_all_employee_requests],
                                      permission_scopes: { "view_all_employee_requests" => "all_branches" })
      sign_in create(:user, business: business, permission_role: role)
      get employee_data_requests_path
      expect(row_ids).to include("join-row-#{join_request.id}")
      expect(page.at_css('[data-testid="registration-link"]')).to be_nil
      expect(page.at_css(%([data-testid="join-row-#{join_request.id}"] .td-actions a)).text).to eq(I18n.t("employee_data_requests.index.view"))
    end

    it "never lists another business's requests" do
      sign_in create(:user, :owner, business: create(:business))
      get employee_data_requests_path
      expect(row_ids).to be_empty
    end
  end

  describe "old registration request links" do
    before { sign_in owner }

    it "redirect to the unified list, keeping the status" do
      get "/admin/registration_requests"
      expect(response).to redirect_to("/employee_data_requests?status=pending_review")
      get "/admin/registration_requests?status=expired"
      expect(response).to redirect_to("/employee_data_requests?status=expired")
      get "/admin/registration_requests?status=bogus"
      expect(response).to redirect_to("/employee_data_requests?status=pending_review")
    end

    it "redirect to the request's new page and photo" do
      get "/admin/registration_requests/#{join_request.id}"
      expect(response).to redirect_to(employee_data_requests_join_request_path(join_request))
      get "/admin/registration_requests/#{join_request.id}/document?side=back"
      expect(response).to redirect_to(document_employee_data_requests_join_request_path(join_request, side: "back"))
    end

    it "no longer accept a decision" do
      post "/admin/registration_requests/#{join_request.id}/approve", params: { hire_date: "2026-12-01" }
      expect(response).to have_http_status(:not_found)
      expect(join_request.reload.status).to eq("pending_review")
    end
  end
end
