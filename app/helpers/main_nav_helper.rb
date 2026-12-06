# Main navigation — the single definition of the app's top-level navigation.
#
# Three presentations render from it, so no permission check exists twice:
#   • the icon rail (layouts/_app_rail, ≥1024px),
#   • the labelled drawer (layouts/_sidebar, <1024px),
#   • the secondary navigation of the Employees and Administration sections
#     (layouts/_workspace, via #current_secondary_nav).
#
# Attendance & Shifts and Performance are not top-level sections: they are
# expandable groups nested inside Employees in every presentation (drawer
# group, Employees rail icon, Employees secondary navigation). Their sections,
# permission checks and active states stay in WorkspaceHelper.
#
# Each link keeps exactly the permission check and is-active condition the
# sidebar used before the rail existed; workspaces (Finance, Inventory, …)
# keep theirs in WorkspaceHelper.
module MainNavHelper
  NavLink = Struct.new(:key, :label, :path, :active, :badge, :badge_label, :testid, keyword_init: true)
  RailItem = Struct.new(:key, :label, :path, :icon, :active, :badge, :badge_label, keyword_init: true)

  # Inline SVG bodies (24×24 viewBox, stroke icons) for the main navigation.
  # Keys never overlap WorkspaceHelper::WORKSPACE_ICONS (pinned by a spec):
  # nav_icon looks in both registries.
  NAV_ICONS = {
    home:                   '<rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/>',
    employees:              '<path d="M17 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M23 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>',
    employee_data_requests: '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><line x1="19" y1="8" x2="19" y2="14"/><line x1="22" y1="11" x2="16" y2="11"/>',
    employee_obligations:   '<path d="M9 5H7a2 2 00-2 2v12a2 2 0 002 2h10a2 2 0 002-2V7a2 2 00-2-2h-2"/><rect x="9" y="3" width="6" height="4" rx="1"/><path d="M9 12h6M9 16h4"/>',
    payroll:                '<rect x="2" y="5" width="20" height="14" rx="2"/><line x1="2" y1="10" x2="22" y2="10"/>',
    pay_adjustments:        '<line x1="4" y1="21" x2="4" y2="14"/><line x1="4" y1="10" x2="4" y2="3"/><line x1="12" y1="21" x2="12" y2="12"/><line x1="12" y1="8" x2="12" y2="3"/><line x1="20" y1="21" x2="20" y2="16"/><line x1="20" y1="12" x2="20" y2="3"/><line x1="1" y1="14" x2="7" y2="14"/><line x1="9" y1="8" x2="15" y2="8"/><line x1="17" y1="16" x2="23" y2="16"/>',
    requests:               '<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>',
    administration:         '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/><circle cx="12" cy="11" r="3"/>',
    branches:               '<path d="M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><polyline points="9 22 9 12 15 12 15 22"/>',
    biometric_devices:      '<rect x="2" y="3" width="20" height="14" rx="2"/><path d="M8 21h8M12 17v4"/><circle cx="12" cy="10" r="3"/>',
    permission_roles:       '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/>',
    admin_settings:         '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 0 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 0 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.68 15a1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 0 1 2.83-2.83l.06.06A1.65 1.65 0 0 0 9 4.68a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 0 1 2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/>',
    departments:            '<rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/>',
    job_titles:             '<rect x="2" y="7" width="20" height="14" rx="2"/><path d="M16 7V5a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v2"/>',
    audit_failures:         '<path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/>',
    my_attendance:          '<path d="M9 11l3 3L22 4"/><path d="M21 12v7a2 2 01-2 2H5a2 2 01-2-2V5a2 2 012-2h11"/>',
    my_shifts:              '<rect x="3" y="4" width="18" height="18" rx="2"/><line x1="16" y1="2" x2="16" y2="6"/><line x1="8" y1="2" x2="8" y2="6"/><line x1="3" y1="10" x2="21" y2="10"/>',
    my_reviews:             '<path d="M11.48 3.5l2.6 5.27 5.82.85-4.21 4.1.99 5.8L11.48 17l-5.2 2.73.99-5.8L3.06 9.62l5.82-.85z"/>',
    user_menu_password:     '<rect x="3" y="11" width="18" height="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>',
    user_menu_sign_out:     '<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><polyline points="16 17 21 12 16 7"/><line x1="21" y1="12" x2="9" y2="12"/>'
  }.freeze

  # Navigation-group sections that get a secondary navigation of their own
  # (decision 1, 2026-12-05): their links, shown beside the content.
  NAV_GROUP_KEYS = %i[employees administration].freeze

  def nav_icon(key, size: 16)
    body = NAV_ICONS.fetch(key) { WorkspaceHelper::WORKSPACE_ICONS.fetch(key) }
    # Static, developer-authored SVG markup (no user input).
    %(<svg width="#{size}" height="#{size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">#{body}</svg>).html_safe # rubocop:disable Rails/OutputSafety
  end

  # ── Management navigation ────────────────────────────────────────────────

  def nav_home_active?
    current_page?(root_path)
  end

  # Employees: people + payroll + requests (the Employees group's own links;
  # Attendance & Shifts and Performance follow as nested groups — see
  # #nav_employee_workspaces).
  def nav_employee_links
    @nav_employee_links ||= begin
      show_adjustments = current_user.can?(:view_adjustments) || current_user.can?(:manage_adjustments) || current_user.can?(:approve_adjustments)
      show_requests    = current_user.can?(:approve_requests) || current_user.can?(:view_requests)
      payroll_active   = controller_name.in?(%w[payroll_periods payroll_entries payroll_adjustments payroll_line_items])
      requests_active  = controller_name == "employee_requests" && !request.path.start_with?("/admin")
      [
        (nav_link(:employees, t("nav.employees"), admin_users_path, request.path.start_with?("/admin/users")) if current_user.can?(:view_employees)),
        # Employee Add Requests: nested under "Employees" (never top-level),
        # shown with any Employee Add Request permission.
        (nav_link(:employee_data_requests, t("nav.employee_data_requests"), employee_data_requests_path,
                  controller_name == "employee_data_requests", testid: "nav-employee-data-requests") if policy(EmployeeDataRequest).index?),
        (nav_link(:employee_obligations, t("nav.employee_obligations"), admin_employee_obligations_path,
                  request.path.start_with?("/admin/employee_obligations")) if current_user.can?(:manage_obligations)),
        (nav_link(:payroll, t("nav.payroll"), payroll_periods_path, payroll_active) if current_user.can?(:view_payroll)),
        (nav_link(:pay_adjustments, t("nav.adjustments"), adjustments_path, controller_name == "adjustments") if show_adjustments),
        (nav_link(:requests, t("nav.requests"), employee_requests_path, requests_active) if show_requests)
      ].compact
    end
  end

  # Attendance & Shifts and Performance — nested groups of Employees, each with
  # the sections the user can open; hidden when there is none (WorkspaceHelper).
  def nav_employee_workspaces
    @nav_employee_workspaces ||= WorkspaceHelper::EMPLOYEE_WORKSPACE_KEYS.filter_map { |key| workspace(key) }
  end

  def nav_general_workspaces
    @nav_general_workspaces ||= WorkspaceHelper::GENERAL_WORKSPACE_KEYS.filter_map { |key| workspace(key) }
  end

  # Administration (system configuration). The audit-failure escalation count
  # shows once per page: on the group heading when the section has 2+ links,
  # otherwise on the Audit Failures link itself (see #nav_admin_group_badge).
  def nav_admin_links
    @nav_admin_links ||= begin
      links = [
        (nav_link(:branches, t("nav.branches"), admin_branches_path, request.path.start_with?("/admin/branches")) if current_user.can?(:manage_branches)),
        (nav_link(:biometric_devices, t("nav.biometric_devices"), admin_biometric_devices_path,
                  request.path.start_with?("/admin/biometric_devices")) if current_user.can?(:manage_devices)),
        (nav_link(:permission_roles, t("nav.permission_roles"), admin_permission_roles_path,
                  request.path.start_with?("/admin/permission_roles")) if current_user.can?(:manage_roles)),
        (nav_link(:admin_settings, t("nav.settings"), admin_settings_path, request.path.start_with?("/admin/settings")) if current_user.can?(:manage_settings)),
        (nav_link(:departments, t("nav.departments"), admin_departments_path,
                  request.path.start_with?("/admin/departments")) if current_user.can?(:manage_evaluation_templates)),
        (nav_link(:job_titles, t("nav.job_titles"), admin_job_titles_path, request.path.start_with?("/admin/job_titles")) if policy(JobTitle).index?),
        (nav_link(:audit_failures, t("nav.audit_failures"), audit_failures_path,
                  request.path.start_with?("/audit_failures")) if policy(PendingAuditEvent).index?)
      ].compact
      audit = links.find { |link| link.key == :audit_failures }
      if audit && links.size < 2 && nav_audit_escalations.positive?
        audit.badge       = nav_audit_escalations
        audit.badge_label = t("nav.audit_failures_escalated", count: nav_audit_escalations)
      end
      links
    end
  end

  def nav_audit_escalations
    return 0 unless policy(PendingAuditEvent).index?

    audit_failure_escalation_count
  end

  # The escalation count for the Administration heading / rail icon (0 when it
  # is shown on the link instead).
  def nav_admin_group_badge
    nav_admin_links.size >= 2 ? nav_audit_escalations : 0
  end

  def nav_employees_group_active?
    nav_employee_links.any?(&:active) || nav_employee_workspaces.any? { |ws| ws.key == current_workspace&.key }
  end

  # The signed-in user's role line (drawer footer and user menu).
  def nav_user_role_label
    current_user.permission_role&.name.presence || (current_user.owner? ? "Super Admin" : t("nav.staff"))
  end

  # ── Staff navigation (no management access) ──────────────────────────────

  def nav_staff_links
    @nav_staff_links ||= [
      nav_link(:home, t("nav.home"), root_path, nav_home_active?),
      nav_link(:my_attendance, t("nav.my_attendance"), attendance_records_path, controller_name == "attendance_records"),
      nav_link(:my_shifts, t("nav.my_shifts"), shift_assignments_path, controller_name == "shift_assignments"),
      nav_link(:requests, t("nav.requests"), employee_requests_path, controller_name == "employee_requests"),
      (nav_link(:payroll, t("nav.payroll"), payroll_periods_path, controller_name.in?(%w[payroll_periods payroll_entries])) if current_user.can?(:view_payroll)),
      # Employees see their own approved adjustments (Scope-enforced).
      nav_link(:pay_adjustments, t("nav.adjustments"), adjustments_path, controller_name == "adjustments"),
      (nav_link(:my_reviews, t("nav.my_reviews"), performance_reviews_path,
                controller_name == "reviews" && controller_path.start_with?("performance")) if current_user.can?(:view_monthly_reviews))
    ].compact
  end

  # ── Icon rail ────────────────────────────────────────────────────────────

  # One entry per top-level section, in workflow order.
  def nav_rail_items
    return nav_staff_links.map { |link| rail_item_from(link) } unless current_user.management_sidebar?

    items = [ RailItem.new(key: :home, label: t("nav.home"), path: root_path, icon: :home, active: nav_home_active?) ]
    if nav_employee_links.any? || nav_employee_workspaces.any?
      items << RailItem.new(key: :employees, label: t("nav.section_employees"), path: nav_employees_root_path,
                            icon: :employees, active: nav_employees_group_active?)
    end
    nav_general_workspaces.each do |ws|
      items << RailItem.new(key: ws.key, label: ws.title, path: ws.root_path, icon: ws.icon,
                            active: ws.key == current_workspace&.key)
    end
    if nav_admin_links.any?
      items << RailItem.new(key: :administration, label: t("nav.section_administration"), path: nav_admin_links.first.path,
                            icon: :administration, active: nav_admin_links.any?(&:active),
                            badge: nav_audit_escalations,
                            badge_label: t("nav.audit_failures_escalated", count: nav_audit_escalations))
    end
    items
  end

  # ── Secondary navigation ─────────────────────────────────────────────────

  # The section navigation shown beside the content: the current workspace's,
  # or — on an Employees / Administration page — that group's links, in the
  # same Workspace shape so layouts/_workspace renders both. Attendance &
  # Shifts and Performance pages show the Employees navigation, with their own
  # sections in its nested group. nil elsewhere.
  def current_secondary_nav
    return @current_secondary_nav if defined?(@current_secondary_nav)

    ws = current_workspace
    @current_secondary_nav =
      if ws.nil?
        current_nav_group_workspace
      elsif WorkspaceHelper::EMPLOYEE_WORKSPACE_KEYS.include?(ws.key)
        nav_employees_workspace
      else
        ws
      end
  end

  private

  def nav_link(key, label, path, active, testid: nil)
    NavLink.new(key: key, label: label, path: path, active: active ? true : false, testid: testid)
  end

  def rail_item_from(link)
    RailItem.new(key: link.key, label: link.label, path: link.path, icon: link.key, active: link.active)
  end

  # The Employees entry's destination: its first link, else the first nested
  # group's first section.
  def nav_employees_root_path
    nav_employee_links.first&.path || nav_employee_workspaces.first&.root_path
  end

  def current_nav_group_workspace
    return nil unless current_user.management_sidebar?
    return nav_employees_workspace if nav_employee_links.any?(&:active)
    return nil unless nav_admin_links.any?(&:active)

    nav_group_workspace(:administration, "nav.section_administration", nav_admin_links, nav_admin_links.first.path)
  end

  # The Employees secondary navigation: its own links, then Attendance & Shifts
  # and Performance as nested groups.
  def nav_employees_workspace
    return nil if nav_employee_links.empty? && nav_employee_workspaces.empty?

    nav_group_workspace(:employees, "nav.section_employees", nav_employee_links, nav_employees_root_path,
                        nested: nav_employee_workspaces)
  end

  def nav_group_workspace(key, title_key, links, root_path, nested: [])
    sections = links.map do |link|
      WorkspaceHelper::Section.new(key: link.key, label: link.label, path: link.path, group: nil,
                                   primary: true, active: link.active)
    end
    WorkspaceHelper::Workspace.new(key: key, title: t(title_key), subtitle: nil, icon: key, root_path: root_path,
                                   groups: {}, sections: sections, nested: nested)
  end
end
