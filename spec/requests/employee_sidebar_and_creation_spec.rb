require "rails_helper"

# Two separate workflows, two separate permission sets:
#   A) direct employee creation ("إضافة موظف")   — manage_employees (UserPolicy#create?)
#   B) Employee Add Requests (طلبات إضافة الموظفين) — the employee_onboarding group
# Neither grants the other; the main navigation (the mobile Menu) nests B under "Employees".
RSpec.describe "Employees sidebar and direct employee creation", type: :request do
  let(:business) { create(:business).tap { |b| seed_job_titles(b) } }
  let(:onboarding_permissions) { PermissionRole::PERMISSION_GROUPS[:employee_onboarding] }

  # A permission plus everything it depends on (roles must satisfy dependencies).
  def with_dependencies(*perms)
    perms.map(&:to_s).flat_map { |p| [ p, *with_dependencies(*PermissionRole::PERMISSION_DEPENDENCIES.fetch(p, [])) ] }.uniq
  end

  def user_with(*perms, **attrs)
    edr_user_with(*with_dependencies(*perms), business: business, preferred_locale: "ar", **attrs)
  end

  def html_of(path)
    get path
    Nokogiri::HTML(response.body)
  end

  def add_employee_button(html) = html.at_css("[data-testid='add-employee']")
  # The main navigation (Menu + module screens — the former drawer's
  # replacement below 1024px) as the signed-in user sees it.
  def nav_html = Nokogiri::HTML(main_nav_html)
  def nav_links_to(html, path) = html.css(".app-menu a[href='#{path}']")
  def sidebar_link(html)        = nav_links_to(html, employee_data_requests_path)

  # The Menu module holding `node`: the module whose screen lists it, or — for
  # a module with a single page — the card itself.
  def sidebar_group_key(node)
    return node["data-testid"].delete_prefix("menu-module-") if node["data-testid"].to_s.start_with?("menu-module-")

    node.ancestors.find { |a| a["data-testid"].to_s.start_with?("menu-section-") }
        &.then { |g| g["data-testid"].delete_prefix("menu-section-") }
  end

  let(:new_employee_params) do
    { user: { first_name: "سارة", last_name: "علي", phone_number: "01055555555" } }
  end

  describe "direct employee creation (إضافة موظف)" do
    it "hides the button from a user who can view but not manage employees" do # 1
      sign_in user_with(:view_employees)
      expect(add_employee_button(html_of(admin_users_path))).to be_nil
    end

    it "blocks the creation page and endpoint without manage_employees, even by direct URL" do # 2, 3
      sign_in user_with(:view_employees)
      get new_admin_user_path
      expect(response).to redirect_to(root_path)
      expect { post admin_users_path, params: new_employee_params }.not_to change(User, :count)
      expect(response).to redirect_to(root_path)
    end

    it "is not granted by any Employee Add Request permission" do # 4, 5
      requester = user_with(:create_employee_requests, :view_employees)
      sign_in requester
      expect(add_employee_button(html_of(admin_users_path))).to be_nil
      get new_admin_user_path
      expect(response).to redirect_to(root_path)
      expect { post admin_users_path, params: new_employee_params }.not_to change(User, :count)

      # …while the same user can submit an Employee Add Request.
      expect { post employee_data_requests_path, params: { employee_data_request: edr_params } }
        .to change(EmployeeDataRequest, :count).by(1)
    end

    it "is not granted by reviewer/approver request permissions either" do
      reviewer = user_with(*onboarding_permissions, scopes: { view_all_employee_requests: "all_branches" })
      sign_in reviewer
      get new_admin_user_path
      expect(response).to redirect_to(root_path)
      expect { post admin_users_path, params: new_employee_params }.not_to change(User, :count)
    end

    it "works exactly as before with manage_employees" do # 10
      sign_in user_with(:manage_employees)
      expect(add_employee_button(html_of(admin_users_path))).to be_present
      get new_admin_user_path
      expect(response).to have_http_status(:ok)
      expect { post admin_users_path, params: new_employee_params }.to change(User, :count).by(1)
      expect(response).to redirect_to(admin_users_path)
    end

    it "shows the button to the super admin (owner)" do
      owner = create(:user, business: business).tap { |u| business.update!(owner: u) }
      sign_in owner
      expect(add_employee_button(html_of(admin_users_path))).to be_present
    end
  end

  describe "sidebar" do
    it "nests Employee Add Requests under Employees, never as a top-level item" do # 6, 7
      sign_in user_with(:create_employee_requests, :view_employees)
      html = nav_html
      links = sidebar_link(html)
      expect(links.size).to eq(1)
      expect(sidebar_group_key(links.first)).to eq("employees")
      expect(links.first.text.strip).to eq("طلبات إضافة الموظفين")
      # Plain employees link sits in the same group.
      employees_link = nav_links_to(html, admin_users_path).first
      expect(sidebar_group_key(employees_link)).to eq("employees")
    end

    it "still nests it under Employees for a requester who can't view employees" do # 4
      sign_in user_with(:create_employee_requests)
      html = nav_html
      expect(sidebar_group_key(sidebar_link(html).first)).to eq("employees")
      expect(nav_links_to(html, admin_users_path)).to be_empty
    end

    it "hides the entry from users with no Employee Add Request permission" do # 8
      sign_in user_with(:view_employees, :manage_employees)
      expect(sidebar_link(nav_html)).to be_empty
      get employee_data_requests_path
      expect(response).to redirect_to(root_path)
    end

    it "shows the entry for each Employee Add Request permission" do # 9
      onboarding_permissions.each do |perm|
        sign_in user_with(perm)
        expect(sidebar_link(nav_html).size).to eq(1), "#{perm} did not show the entry"
        get employee_data_requests_path
        expect(response).to have_http_status(:ok), "#{perm} could not open the list"
      end
    end

    it "shows everything to the super admin" do
      owner = create(:user, business: business).tap { |u| business.update!(owner: u) }
      sign_in owner
      html = nav_html
      expect(sidebar_group_key(sidebar_link(html).first)).to eq("employees")
      expect(nav_links_to(html, admin_users_path)).to be_present
    end
  end
end
