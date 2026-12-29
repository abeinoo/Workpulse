Rails.application.routes.draw do
  devise_for :users, controllers: {
    sessions: "users/sessions"
  }, skip: [ :passwords, :registrations ]

  # /users/sign_up no longer claims accounts (retired 2026-12-27: an existing
  # account was claimable by its mobile number alone). It explains that an
  # administrator's invitation activates an account; joining a business is
  # /join (registration link / QR) and the 3asb directory. Devise's account edit / update / destroy / cancel
  # routes are not drawn: account fields change only through
  # OrganizationAccess::Accounts and deletion only through
  # OrganizationAccess::DeleteUser (BUG-051).
  devise_scope :user do
    # Two-step sign-in (SEC-SIGNIN-1): identifier first, then the password or
    # the "New to Work Pulse" screen. The password still posts to Devise's
    # POST /users/sign_in.
    post "users/sign_in/identifier", to: "users/sessions#identify",          as: :identify_user_session
    get  "users/sign_in/password",   to: "users/sessions#password",          as: :password_user_session
    get  "users/sign_in/welcome",    to: "users/sessions#new_to_work_pulse", as: :new_to_work_pulse_user_session

    get  "users/sign_up", to: "users/registrations#new",    as: :new_user_registration
    post "users",         to: "users/registrations#create", as: :user_registration
  end

  # OTP self-registration through a business link / QR (flag registration).
  get  "join",           to: "users/registration_requests#show",      as: :join
  post "join",           to: "users/registration_requests#create"
  get  "join/verify",    to: "users/registration_requests#verify",    as: :verify_join
  post "join/confirm",   to: "users/registration_requests#confirm",   as: :confirm_join
  post "join/resend",    to: "users/registration_requests#resend",    as: :resend_join
  get  "join/submitted", to: "users/registration_requests#submitted", as: :join_submitted

  # Retired 2026-12-27: the one-time-code account activation pages. Every
  # action redirects to sign-in with a notice; accounts are activated through
  # an administrator's invitation link (3asb /activate?invitation=…).
  scope "users", module: "users", as: "users" do
    resource :activation, only: %i[new create] do
      get   :verify
      post  :confirm
      post  :resend
      get   :password
      patch :complete
    end
  end

  # Sensitive attachments, streamed through an authorized action (S-1b).
  get "files/:token(/:variant)", to: "protected_files#show", as: :protected_file,
                                 constraints: { variant: /preview/ }

  # ── API (mobile app) ──────────────────────────────────────────────────────
  namespace :api do
    namespace :v1 do
      post   "auth/login",  to: "sessions#create"
      delete "auth/logout", to: "sessions#destroy"
      # The caller's own session CSRF token for same-origin browser clients (React Web).
      get    "auth/csrf",   to: "auth/csrf_tokens#show"

      # OTP self-registration (public; flag registration).
      post "registration_links/resolve",      to: "registration_links#resolve"
      post "registration_requests",           to: "registration_requests#create"
      post "registration_requests/resend",    to: "registration_requests#resend"
      post "registration_requests/status",    to: "registration_requests#status"
      post "registration_requests/verify",    to: "registration_requests#verify"
      # Business discovery + self-service join requests (public; flag registration).
      get  "business_directory",                    to: "business_directory#index"
      get  "business_directory/:id/logo",           to: "business_directory#logo", as: :business_directory_logo
      post "business_join_requests/validate",       to: "business_join_requests#validate"
      post "business_join_requests/submit",         to: "business_join_requests#submit"
      post "business_join_requests",                to: "business_join_requests#create"
      post "business_join_requests/resend",         to: "business_join_requests#resend"
      post "business_join_requests/status",         to: "business_join_requests#status"
      post "business_join_requests/verify",         to: "business_join_requests#verify"

      # Account invitation activation (public; 2026-12-27;
      # docs/architecture/account_invitations.md). Open → verify a stored
      # contact (email code / Google) → activate → signed in.
      post "auth/invitation/open",              to: "auth/invitations#open"
      post "auth/invitation/email_code",        to: "auth/invitations#start_email_code"
      post "auth/invitation/email_code/resend", to: "auth/invitations#resend_email_code"
      post "auth/invitation/email_code/verify", to: "auth/invitations#verify_email_code"
      post "auth/invitation/google",            to: "auth/invitations#verify_google"
      post "auth/invitation/activate",          to: "auth/invitations#activate"

      # Retired 2026-12-27 (one-time-code activation that set a password):
      # every action answers 404; accounts are activated by invitation.
      post "auth/activation",          to: "auth/activations#create"
      post "auth/activation/resend",   to: "auth/activations#resend"
      post "auth/activation/status",   to: "auth/activations#status"
      post "auth/activation/verify",   to: "auth/activations#verify"
      post "auth/activation/complete", to: "auth/activations#complete"

      # The signed-in user's own context (identity, business, effective access).
      get  "me",                         to: "me#show"

      # Branches (locations) — manage_branches; writes through the
      # OrganizationAccess branch lifecycle services.
      resources :branches, only: %i[index show create update destroy] do
        member do
          patch :deactivate
          patch :reactivate
        end
      end

      # Business reference data: departments, job titles, the holiday calendar.
      resources :departments, only: %i[index show create update destroy]
      resources :job_titles,  only: %i[index create update]
      resources :holidays,    only: %i[index create update destroy]

      # Employees (read): the Employees list and profile header (UserPolicy).
      resources :employees, only: %i[index show create update] do
        member do
          patch :activate
          patch :deactivate
        end
      end

      # OTP self-service contact change (flag contact_change).
      post "me/contact_changes",         to: "me/contact_changes#create"
      post "me/contact_changes/resend",  to: "me/contact_changes#resend"
      post "me/contact_changes/status",  to: "me/contact_changes#status"
      post "me/contact_changes/confirm", to: "me/contact_changes#confirm"

      # OTP contact verification of the signed-in user (flag contact_verification).
      post "me/contact_verifications",         to: "me/contact_verifications#create"
      post "me/contact_verifications/resend",  to: "me/contact_verifications#resend"
      post "me/contact_verifications/status",  to: "me/contact_verifications#status"
      post "me/contact_verifications/confirm", to: "me/contact_verifications#confirm"

      # API token authentication (PR #223; T-1…T-7). The cookie login above is unchanged (T-7).
      post   "auth/tokens",          to: "auth/tokens#create"
      post   "auth/tokens/refresh",  to: "auth/tokens#refresh"
      delete "auth/tokens/current",  to: "auth/tokens#destroy"
      get    "auth/sessions",        to: "auth/sessions#index"
      delete "auth/sessions",        to: "auth/sessions#destroy_all"
      delete "auth/sessions/:id",    to: "auth/sessions#destroy"

      # Passwordless email one-time-code sign-in (docs/architecture/authentication_modernization.md).
      # 404 until config/authentication.yml enables it. Issues the existing cookie
      # session or API tokens; never creates an account.
      post   "auth/email_otp",          to: "auth/email_otps#create"
      post   "auth/email_otp/resend",   to: "auth/email_otps#resend"
      post   "auth/email_otp/session",  to: "auth/email_otps#create_session"
      post   "auth/email_otp/tokens",   to: "auth/email_otps#create_tokens"

      # Phone one-time-code sign-in, API only (docs/architecture/phone_otp_sign_in.md).
      # 404 until the database switch or a business override offers it. Its browser
      # session never signs in to the HTML pages.
      post   "auth/phone_otp",          to: "auth/phone_otps#create"
      post   "auth/phone_otp/resend",   to: "auth/phone_otps#resend"
      post   "auth/phone_otp/session",  to: "auth/phone_otps#create_session"
      delete "auth/phone_otp/session",  to: "auth/phone_otps#destroy_session"
      get    "auth/phone_otp/csrf",     to: "auth/phone_otps#csrf"
      post   "auth/phone_otp/tokens",   to: "auth/phone_otps#create_tokens"

      # Google Sign-In (docs/architecture/google_sign_in.md; G-1…G-6). 404 until
      # config/google_sign_in.yml enables it. Issues the existing cookie session
      # or API tokens; never creates an account. A first sign-in links an
      # existing account automatically only on a verified, authoritative,
      # exactly matching email (authentication_modernization.md §6).
      post   "auth/google/nonce",               to: "auth/google_nonces#create"
      post   "auth/google/session",             to: "auth/google_sessions#create"
      post   "auth/google/tokens",              to: "auth/google_tokens#create"
      get    "me/external_identities",          to: "me/external_identities#index"
      post   "me/external_identities/google",   to: "me/external_identities#create"
      delete "me/external_identities/google",   to: "me/external_identities#destroy"

      # Only actions the API serves are routed (BUG-047; spec/routing/api_routes_resolve_spec.rb).
      # There is no users, businesses or branches API — only the nested salary profiles.
      resources :users, only: [] do
        resources :salary_profiles, only: [ :index, :show, :create, :update ]
      end
      resources :shifts, except: [ :new, :edit ] do
        resources :penalty_rules, only: [ :index, :create, :update, :destroy ]
      end
      resources :shift_assignments, except: [ :new, :edit ]

      post "attendance/check_in",  to: "attendance#check_in"
      post "attendance/check_out", to: "attendance#check_out"
      get  "attendance/today",     to: "attendance#today"
      post "attendance/punch",     to: "punches#create"

      # Attendance record writes beyond the time adjustment (standard contract):
      # manual entry, bulk grid, soft delete.
      post   "attendance_records/bulk", to: "attendance_entries#bulk",    as: :attendance_records_bulk
      post   "attendance_records",      to: "attendance_entries#create",  as: :attendance_record_entries
      delete "attendance_records/:id",  to: "attendance_entries#destroy", as: :attendance_record_entry
      resources :attendance_records, only: [ :index, :show, :update ]

      # Advance payment + punch-correction prefill (standard contract). Declared
      # before the resource so attendance_for_date is not read as an :id.
      get   "employee_requests/attendance_for_date", to: "request_payments#attendance_for_date",
                                                     as: :employee_request_attendance_for_date
      post  "employee_requests/bulk_pay",            to: "request_payments#bulk_pay", as: :employee_requests_bulk_pay
      patch "employee_requests/:id/pay",             to: "request_payments#pay",      as: :employee_request_pay
      resources :employee_requests, only: [ :index, :show, :create ] do
        member do
          patch :approve
          patch :reject
          patch :cancel
        end
      end

      resources :advances, only: [ :index, :show ]

      # Standalone payroll adjustments: list and review (Adjustments::BulkReview).
      resources :adjustments, only: %i[index show create update destroy] do
        member do
          patch :approve
          patch :reject
        end
        collection do
          post :bulk_approve
          post :bulk_reject
          post :bulk, action: :bulk_create
        end
      end

      namespace :reports do
        get "payroll/summary", to: "payroll#summary"
        get "payroll/export",  to: "payroll#export"
        get "attendance",      to: "attendance#summary"
      end

      resources :payroll_periods, only: [ :index, :show, :create, :destroy ] do
        member do
          patch :submit_for_review
          patch :approve_all_pending
          patch :finalize
          patch :mark_paid
          patch :regenerate
          patch :reopen
          patch :complete_branch_review
        end
        resources :payroll_entries,     only: [ :index, :show, :update ]
        resources :payroll_adjustments, only: [ :index, :create, :destroy ]
        # The bank-transfer CSV of a finalized / paid period (salary view audited).
        get :bank_transfer_export, to: "payroll_bank_transfer_exports#show"
      end

      # Salary Payment Holds: list, place, release.
      resources :salary_payment_holds, only: %i[index create] do
        member { patch :release }
      end

      # Inventory (read): catalogue, warehouses, reports.
      scope "inventory", as: "inventory" do
        resources :products, only: %i[index show], controller: "inventory_products"
        get "brands",             to: "inventory_catalogue#brands"
        get "product_categories", to: "inventory_catalogue#product_categories"
        resources :warehouses, only: %i[index show], controller: "inventory_warehouses"
        get "reports/current_stock", to: "inventory_reports#current_stock", as: :current_stock_report
        resources :stock_issues, only: %i[index show]
        resources :goods_receipts, only: %i[index show create update] do
          member do
            patch :submit
            patch :approve
            patch :reject
            patch :confirm
            patch :void
            patch :cancel
          end
        end
      end

      # Audit-failure dashboard (R3.1, monitor_audit_failures): read-only.
      resources :audit_failures, only: %i[index show]

      # Permission Roles (manage_roles): catalogue, CRUD, members.
      resources :permission_roles, only: %i[index show create update destroy] do
        collection { get :catalog }
        member do
          post   :assign_user
          delete :remove_user
        end
      end

      # Performance: monthly reviews and observations (read + write).
      resources :performance_reviews, only: %i[index show create update destroy] do
        collection do
          get :employees
          get :composer
        end
        member do
          patch :submit
          patch :finalize
        end
      end
      resources :performance_observations, only: %i[index show create update destroy] do
        collection { get :criteria }
      end

      resources :payroll_line_items, only: [] do
        member do
          patch :approve
          patch :reject
        end
      end
    end
  end

  get "up" => "rails/health#show", as: :rails_health_check

  # Provider webhooks (outside /api; authenticated only by the provider's own
  # scheme — Webhooks::MetaWhatsappController, owner decision D5 2026-12-17).
  get  "webhooks/meta/whatsapp" => "webhooks/meta_whatsapp#verify",  as: :meta_whatsapp_webhook, format: false
  post "webhooks/meta/whatsapp" => "webhooks/meta_whatsapp#receive", format: false

  # Business audit-failure dashboard (R3.1): read-only, monitor_audit_failures.
  resources :audit_failures, only: [ :index, :show ]

  # Holiday Calendar (R6): one business-wide calendar, manage_holidays.
  resources :holidays, except: [ :show ]

  # ── Super Admin ───────────────────────────────────────────────────────────
  namespace :admin do
    # Self-registration review moved into Employee Add Requests (2026-12-25):
    # old GET links (bookmarks, history) land on the unified list or the
    # request's new page. Approve / reject exist only on the new page.
    get "registration_requests", as: nil, to: redirect(status: 302) { |_params, request|
      status = request.query_parameters["status"].presence_in(RegistrationRequest::STATUSES) || "pending_review"
      "/employee_data_requests?#{{ status: status }.to_query}"
    }
    get "registration_requests/:id", as: nil, constraints: { id: /\d+/ },
                                     to: redirect("/employee_data_requests/join_requests/%{id}", status: 302)
    get "registration_requests/:id/document", as: nil, constraints: { id: /\d+/ }, to: redirect(status: 302) { |params, request|
      side = request.query_parameters["side"].presence_in(%w[front back])
      "/employee_data_requests/join_requests/#{params[:id]}/document#{"?side=#{side}" if side}"
    }
    # OTP self-registration link / QR management (D3) — opened from Employee Add Requests.
    resource :registration_link, only: %i[show] do
      post :rotate
      post :revoke
    end
    # "Accept Employee Join Requests" (2026-12-28): the business's own decision
    # for the 3asb directory; shown on Settings and on the registration link page.
    resource :join_request_setting, only: %i[update]
    # Account invitation for an existing, pending employee (2026-12-27; replaces
    # the one-time-code activation invite). create shows the link once.
    post   "users/:user_id/account_invitation", to: "account_invitations#create",  as: :user_account_invitation
    delete "users/:user_id/account_invitation", to: "account_invitations#destroy"
    root to: "dashboard#index"

    resource :settings, only: [ :show, :update ]

    resources :users do
      resources :salary_profiles, only: [ :new, :create, :edit, :update ]
      resources :salary_payment_holds, only: [ :create ]
      resource  :employee_insurance_profile, only: [ :edit, :update ]
      resource  :password, only: [ :edit, :update ], controller: "user_passwords"
      # Revoke one API device session (T-4; UserPolicy#reset_password?).
      resources :api_sessions, only: [ :destroy ]
      collection do
        post :export
        # National ID photos as one ZIP (UserPolicy#export_id_documents?).
        post :export_id_documents
      end
      member do
        patch :transfer_ownership
        patch :toggle_active
        # National ID images, streamed through an authorized action (never an
        # Active Storage URL). size: thumb | preview | full.
        get "national_id/:side(/:size)", action: :national_id, as: :national_id,
                                          constraints: { side: /front|back/, size: /thumb|preview|full/ }
      end
    end
    resources :salary_payment_holds, only: [] do
      member { patch :release }
    end

    resources :branches do
      member do
        patch :deactivate
        patch :reactivate
      end
    end

    resources :shifts do
      resources :penalty_rules, only: [ :new, :create, :edit, :update, :destroy ]
    end

    resources :attendance_records, only: [ :index, :show, :update ]

    resources :attendance_imports, only: [ :new, :create, :show ] do
      member do
        patch  :confirm
        delete :cancel
        get    :failed_rows
      end
      collection do
        get :template
      end
    end

    resources :biometric_devices do
      member do
        patch :regenerate_token
      end
    end

    resources :biometric_punch_logs, only: [ :index, :show ]

    resources :permission_roles do
      member do
        post   :assign_user
        delete :remove_user
      end
    end

    resources :employee_obligations, except: [ :destroy ] do
      member do
        patch :pause
        patch :resume
        patch :cancel
        patch :postpone
      end
    end

    resources :shift_templates do
      member do
        patch :archive
        patch :unarchive
        get   :apply
        post  :preview_apply
        post  :apply_confirm
      end
    end

    resources :shift_rule_profiles

    # ── Performance: Department Settings ──────────────────────────────────
    resources :departments, except: [ :show ]
    resources :job_titles,  only: [ :index, :new, :create, :edit, :update ]
    resources :evaluation_templates
  end

  # ── Standalone Adjustments (pre-payroll, manager creates / admin approves) ─
  resources :adjustments, only: [ :index, :show, :new, :create, :edit, :update, :destroy ] do
    collection do
      post :bulk_approve
      post :bulk_reject
    end
    member do
      patch :approve
      patch :reject
    end
  end

  # ── Bulk Adjustments (multi-row entry + CSV import) ──────────────────────
  resource :bulk_adjustments, only: [] do
    get  :new,            path: "new"
    post :create,         path: "new"
    get  :import,         path: "import"
    post :preview_import, path: "import/preview"
    post :confirm_import, path: "import/confirm"
    get  :template,       path: "import/template"
  end

  # ── Branch Manager + Employee (shared web routes) ─────────────────────────
  resources :shifts,            only: [ :show ]
  resources :shift_assignments, only: [ :index, :new, :create, :edit, :update, :destroy ] do
    member do
      get   :confirm_end
      patch :end
      get   :confirm_delete
    end
    collection do
      patch  :bulk_end
      delete :bulk_delete
      post   :bulk_assign
      get    :bulk_assign_preview
    end
  end

  post "attendance/check_in",  to: "attendance#check_in",  as: :attendance_check_in
  post "attendance/check_out", to: "attendance#check_out", as: :attendance_check_out

  resources :attendance_records, only: [ :index, :show, :new, :create, :edit, :update, :destroy ] do
    collection do
      get  :bulk
      post :bulk_create,     path: "bulk"
      get  :import,          path: "import"
      post :preview_import,  path: "import/preview"
      post :confirm_import,  path: "import/confirm"
      get  :import_template, path: "import/template"
    end
  end

  resources :employee_requests, only: [ :index, :new, :create, :show ] do
    collection do
      patch :bulk_pay
      get   :attendance_for_date
    end
    member do
      patch :approve
      patch :reject
      patch :pay
      patch :cancel
    end
  end

  # Employee data submission ("طلب إضافة موظف") — personal data + ID photos
  # only; employment configuration happens on the employee after approval.
  # Self-service join and invite-link requests (RegistrationRequest), reviewed
  # inside the same experience; their own workflow and policy. Declared first so
  # /employee_data_requests/join_requests/... never reaches the member routes below.
  scope "employee_data_requests", module: "employee_data_requests", as: "employee_data_requests" do
    resources :join_requests, only: :show, constraints: { id: /\d+/ } do
      member do
        post :approve
        post :reject
        # A directory applicant's ID photo (side=front|back): authorized, never cached.
        get  :document
      end
    end
  end
  resources :employee_data_requests, only: [ :index, :new, :create, :show, :edit, :update ] do
    member do
      patch :correct
      patch :approve
      patch :reject
      patch :request_changes
      get   "documents/:side", action: :document, as: :document, constraints: { side: /front|back/ }
    end
  end

  get "payroll_dashboard", to: "payroll_dashboard#index", as: :payroll_dashboard

  resources :payroll_periods, only: [ :index, :show, :new, :create, :destroy ] do
    member do
      patch :submit_for_review
      patch :complete_branch_review
      patch :request_changes
      patch :resubmit_for_review
      patch :finalize
      patch :mark_paid
      patch :regenerate
      patch :approve_all_pending
      patch :adjust_overtime
      patch :waive_deductions
      patch :mark_all_reviewed
      patch :reopen
      get   :export_bank_transfer
      get   :recalculate_overtime_preview
      patch :recalculate_overtime
      get   :recalculate_preview
      patch :recalculate
    end
    resources :payroll_entries, only: [ :show ] do
      member do
        patch :override_overtime
        patch :mark_reviewed
        patch :pay_released_salary
      end
      resources :payroll_line_items, only: [] do
        member do
          patch :approve
          patch :reject
          patch :waive_deduction
          patch :restore_deduction
          patch :cancel_addition
        end
      end
      resources :payroll_adjustments, only: [ :new, :create ]
    end
    resources :payroll_adjustments, only: [ :destroy ] do
      member do
        patch :approve
        patch :reject
      end
    end
  end

  patch "preferences/locale", to: "preferences#update", as: :user_locale
  patch "locale", to: "locale#update", as: :set_locale

  # Marks today's birthday celebration as seen (shown once per business day).
  resource :birthday_celebration, only: :create

  # ── Mobile app menu (<1024px; navigation only) ────────────────────────────
  # The bottom bar's grid icon opens /menu; a module with several pages opens
  # /menu/:section. Every destination keeps its own authorization.
  get "menu",          to: "menu#show",    as: :menu
  get "menu/:section", to: "menu#section", as: :menu_section

  # ── Profile (employee self-service) ───────────────────────────────────────
  namespace :profile do
    resource :password, only: [ :edit, :update ]
    # OTP contact verification (signed in; flag contact_verification).
    resource :contacts, only: [ :show ] do
      post :start
      get  :verify
      post :confirm
      post :resend
    end
    # OTP self-service contact change (flag contact_change; D12).
    resource :contact_change, only: [ :new, :create ] do
      get  :verify
      post :confirm
      post :resend
    end
  end

  # ── Till (cashier workflow) ───────────────────────────────────────────────
  # DEPRECATED: my_shift was the old standalone cashier landing page.
  # All till operations now flow through Daily Reconciliation (/finance/daily_reconciliations).
  # Route kept for backward compatibility (bookmarks); no longer linked in the UI.
  get "my_shift", to: "till_handovers#my_shift", as: :my_shift

  resources :opening_floats, only: %i[new create]

  resources :till_handovers, only: %i[new create show] do
    member do
      patch :accept
      patch :cancel
      patch :reject
      get   :reverse_form
      patch :reverse
      get   :new_adjustment
      post  :create_adjustment
    end
  end

  resources :deposit_responsibility_transfers, only: %i[show create] do
    member do
      patch :accept
      patch :cancel
      get   :reject_form
      patch :reject
    end
  end

  resources :till_refunds, only: %i[new create]

  resources :till_deposits, only: %i[new create show] do
    member do
      patch :void
      get   :manual_match_modal
      patch :manual_match
      get   :ignore_modal
      patch :ignore
      patch :unignore
    end
  end

  # ── Inventory Management ──────────────────────────────────────────────────
  namespace :inventory do
    root to: "dashboard#index"

    # No independent creation (2026-12-03): a warehouse is created only from a
    # Location's Create / Edit page (Inventory::LocationWarehouseAssociation).
    resources :warehouses, except: %i[new create] do
      # Classifying an unclassified warehouse (kind NULL) — Inventory::WarehouseManager#classify.
      resource :classification, only: %i[new create], controller: "warehouse_classifications"
      # Product availability in this warehouse (the warehouse's Products tab) —
      # Inventory::ProductAvailabilityManager. Member ids are availability rows.
      resources :product_availabilities, path: "products", only: %i[index new create edit update],
                                         controller: "warehouse_product_availabilities" do
        member do
          get  :deactivation
          post :deactivate
          post :reactivate
        end
      end
    end
    # Read-only review of availability rows, per-warehouse settings and stock before
    # any future reconciliation (applies nothing).
    resource :availability_reconciliation, only: :show
    resources :suppliers
    resources :brands,             except: [ :show ]
    resources :product_categories, except: [ :show ]
    resources :products do
      collection do
        get  :import
        post :run_import, path: "import"
        get  :import_template
        get  :next_barcode_code
        # Products excluded from ONE warehouse (?warehouse_id=), with Include
        # again (warehouse_product_availabilities#include_from_product).
        get  :excluded
      end
      member do
        patch :archive
        patch :restore
        # Product availability per warehouse, managed from the product: the
        # section of the Edit page, also standalone for users who manage
        # availability but not product details. One branch card per request
        # (params[:warehouse_id]) — Inventory::ProductAvailabilityManager.
        get   :availability
        patch :availability_settings,  to: "warehouse_product_availabilities#save_from_product"
        get   :availability_exclusion, to: "warehouse_product_availabilities#exclusion_panel"
        post  :availability_exclusion, to: "warehouse_product_availabilities#exclude_from_product"
        post  :availability_inclusion, to: "warehouse_product_availabilities#include_from_product"
      end
    end
    # Quick Issue (Inventory::StockIssueQuickIssue) — a single-product popup
    # in the global modal from every entry point: ?product_id= opens it for
    # that product; without one, a product-selection step opens it.
    resource :quick_issue, only: %i[new create]
    # Stock Issue workflow settings (owner-only; the audited
    # OrganizationAccess::StockIssueWorkflowSettings).
    resource :stock_issue_workflow_settings, only: %i[show update]
    resources :barcode_labels, only: [ :index, :show ]
    resources :purchase_requests, only: [ :index, :show, :new, :create, :edit, :update, :destroy ] do
      collection do
        post :bulk_approve
      end
      member do
        post :submit
        post :approve
        post :reject
        post :cancel
        post :close_remaining
        post :assign_responsible_employee
      end
      # The PR page's item editor (before approval) — Inventory::PurchaseRequestUpdater.
      resources :items, only: [ :create, :update, :destroy ], controller: "purchase_request_items"
      resources :advances, only: [ :new, :create ], controller: "purchase_request_advances" do
        member do
          post :cancel
          post :reverse
        end
      end
    end
    resources :goods_receipts,  only: [ :index, :show, :new, :create, :edit, :update ] do
      member do
        patch :void
        patch :cancel
        post  :confirm
        post  :submit
        post  :approve
        post  :reject
      end
      resources :settlements, only: [ :new, :create ], controller: "goods_receipt_settlements" do
        member do
          patch :reverse
        end
      end
    end
    resources :stock_issues,   only: [ :index, :show, :new, :create, :edit, :update, :destroy ] do
      member do
        patch :void
        patch :cancel
        post  :submit
        post  :approve
        post  :reject
        post  :confirm
      end
      collection do
        get  :import
        post :preview_import, path: "import/preview"
        post :run_import, path: "import"
        get  :import_template
      end
    end
    # Draft import batches from a stock-issue CSV import — not nested under a
    # single stock_issue, since a batch's whole purpose is holding rows that
    # never made it into one.
    resources :stock_issue_import_batches, only: [ :show ] do
      patch :complete, on: :member
      resources :rows, only: [], controller: "stock_issue_import_rows" do
        member do
          patch :resolve
          patch :skip
        end
      end
    end
    # Read-only queue of the transfers waiting for the current user's approval
    # (Inventory::PendingStockTransferApprovals — the same relation as the
    # workspace badge).
    resources :stock_transfer_approvals, only: :index
    # Transfers in Transit / Receiving workspace (to dispatch, to receive,
    # discrepancies, in transit) — Inventory::StockTransferQueues.
    resources :transfers_in_transit, only: :index
    # Draft -> Pending Approval -> Awaiting Dispatch -> In Transit -> Received,
    # Discrepancy -> resolved (Inventory::StockTransfer* services). Direct
    # (legacy) transfers: approval posts at once. No destroy: drafts are cancelled.
    resources :stock_transfers, only: [ :index, :show, :new, :create, :edit, :update ] do
      collection do
        get :availability
        get :replenishment
      end
      member do
        patch :submit
        patch :approve
        patch :reject
        patch :cancel
        patch :dispatch_goods
        patch :receive
        patch :resolve
        patch :void
      end
    end
    resources :stock_adjustments, only: [ :index, :show, :new, :create ] do
      member { patch :void }
    end
    resources :stock_counts do
      member do
        patch :complete
        patch :approve
        patch :reopen
        patch :cancel
        get   :export
        get   :import
        patch :run_import, path: "import"
      end
      # Auto-save of one product's counted quantity (JSON).
      resources :submissions, only: :create, controller: "stock_count_submissions"
    end

    # Workspace landing page for configuration screens (categories, brands).
    get "settings", to: "settings#show", as: :settings

    # Shared barcode → product lookup for scanner-enabled document forms.
    get "barcode_lookup", to: "barcode_lookups#show", as: :barcode_lookup
    # Product image gallery: stage one photo (unattached blob, signed id) while
    # the product is edited; the gallery itself is applied when it is saved.
    post "product_image_uploads", to: "product_image_uploads#create", as: :product_image_uploads
    # Searchable product pickers (product-combobox): name / SKU / barcode.
    get "product_search", to: "product_searches#index", as: :product_search

    # ── Reports ──────────────────────────────────────────────────────────
    get "reports",                    to: "reports#index",              as: :reports
    get "reports/current_stock",      to: "reports#current_stock",      as: :current_stock_report
    get "reports/movements",          to: "reports#movements",          as: :movements_report
    get "reports/movements/export",   to: "reports#export_movements",   as: :movements_report_export
    get "reports/supplier_purchases", to: "reports#supplier_purchases", as: :supplier_purchases_report
    get "reports/low_stock",          to: "reports#low_stock",          as: :low_stock_report
    get "reports/no_movement",        to: "reports#no_movement",        as: :no_movement_report
    get "reports/branch_comparison",  to: "reports#branch_comparison",  as: :branch_comparison_report
    get "reports/branch_comparison/export", to: "reports#export_branch_comparison", as: :branch_comparison_report_export
    get "reports/consumption",        to: "reports#consumption",        as: :consumption_report
    get "reports/transfers",          to: "reports#transfers",          as: :transfers_report
    get "reports/adjustments",        to: "reports#adjustments",        as: :adjustments_report
    get "reports/purchases",          to: "reports#purchases",          as: :purchases_report
  end

  # ── Financial Operations & Expense Management ─────────────────────────────
  namespace :finance do
    root to: "dashboard#index"
    get "dashboard/export_pdf", to: "dashboard#export_pdf", as: :dashboard_export_pdf

    resources :expenses do
      member do
        patch :submit
        patch :approve
        patch :reject
        patch :cancel
      end
      resources :payments, only: [ :new, :create ], controller: "expense_payments"
    end

    resources :balance_requests do
      member do
        patch :submit
        patch :approve
        patch :reject
        patch :mark_paid
        patch :cancel
      end
    end

    resources :payment_methods, except: [ :show ] do
      member do
        patch :move_up
        patch :move_down
      end
    end

    resources :expense_categories, except: [ :show ]
    resources :expense_types, except: [ :show ] do
      collection { get :options, defaults: { format: :json } }
    end
    resources :expense_tags,       except: [ :show ]

    resources :recurring_expenses do
      member { post :generate }
    end

    # ── Reports & Branch Profitability ────────────────────────────────────
    get "reports",                      to: "reports#index",                as: :reports
    get "reports/expenses_by_branch",   to: "reports#expenses_by_branch",   as: :expenses_by_branch_report
    get "reports/expenses_by_category", to: "reports#expenses_by_category", as: :expenses_by_category_report
    get "reports/expenses_by_type",     to: "reports#expenses_by_type",     as: :expenses_by_type_report
    get "reports/expense_trend",        to: "reports#expense_trend",        as: :expense_trend_report
    get "reports/shared_allocation",    to: "reports#shared_allocation",    as: :shared_allocation_report
    get "reports/recurring",            to: "reports#recurring",            as: :recurring_report
    get "reports/custody_balances",     to: "reports#custody_balances",     as: :custody_balances_report
    get "reports/custody_transactions", to: "reports#custody_transactions", as: :custody_transactions_report
    get "reports/negative_balances",    to: "reports#negative_balances",    as: :negative_balances_report
    get "reports/approvals",            to: "reports#approvals",            as: :approvals_report
    get "reports/branch_profitability", to: "reports#branch_profitability", as: :branch_profitability_report
    get "reports/expense_details",      to: "reports#expense_details",      as: :expense_details_report

    resources :custody_accounts do
      resources :custody_transactions, only: [ :create ] do
        member { patch :void }
      end
    end

    resources :daily_reconciliations, only: %i[index show new create] do
      member do
        patch :verify
        patch :assign_depositor
        get   :transfer_deposit_responsibility
        get   :edit_opening_float
        patch :update_opening_float_amounts
        post  :receive_opening_float
        get   :edit_session_totals
        patch :update_session_totals
        get   :edit_day_close_amounts
        patch :update_day_close_amounts
        get   :correct_opening_float
        patch :update_opening_float_correction
      end
      collection do
        post :bulk_receive_opening_float
        post :bulk_settle
        get  :export
      end
    end

    resources :sales_imports, only: %i[index show new create destroy] do
      member do
        get   :edit_column_mapping
        patch :update_column_mapping
        get   :preview_import
        post  :confirm_import
      end
    end

    resources :pos_imports, only: %i[index show new create destroy] do
      member do
        get  :preview_import
        post :confirm_import
        post :ignore_row
      end
    end

    resources :remaining_deposit_balances, only: %i[show] do
      member do
        patch :settle
        patch :write_off
        patch :reassign
      end
    end

    resources :bank_disputes, only: %i[new create show] do
      member do
        patch :submit_to_bank
        patch :start_investigation
        patch :refund
        patch :confirm_successful
        patch :reject
        patch :close
        patch :update_case
        patch :confirm_deposit
      end
    end

    # ── Deposit Verification ──────────────────────────────────────────────────
    resources :bank_statements do
      collection do
        get :sample_csv
      end
      member do
        get   :edit_column_mapping
        patch :update_column_mapping
        get   :preview_import
        post  :confirm_import
        post  :rematch
      end
    end

    resources :bank_statement_transactions, only: %i[show] do
      member do
        get   :manual_match_modal
        patch :match
        patch :unmatch
        patch :ignore
        patch :unignore
      end
    end

    resources :deposit_verifications, only: %i[index] do
      collection do
        post :bulk_ignore
      end
    end
  end

  # ── Laundry Operations ─────────────────────────────────────────────────────
  namespace :laundry do
    root to: "dashboard#index"

    resources :towel_types, except: [ :show ] do
      resources :standard_cost_rates, only: %i[new create]
    end

    resources :towel_transfers, only: %i[index show new create] do
      member do
        # NOTE: not named `dispatch` — that's ActionController::Metal's core
        # routing method; overriding it with a same-named action breaks every
        # action on the controller, not just this one.
        patch :mark_dispatched
        patch :receive
        patch :cancel
      end
    end

    resources :laundry_batches, only: %i[index show new create] do
      member do
        patch :start
        patch :complete
        patch :reverse
      end
      resources :consumptions, only: [ :create ], controller: "laundry_batch_consumptions"
    end

    resources :towel_adjustments, only: %i[index new create]

    get "balances", to: "towel_balances#index", as: :towel_balances

    # NOTE: laundry material consumption is NOT recorded here — the existing
    # Inventory Stock Issue workflow (inventory/stock_issues) is the single
    # source of truth. See Finance::Reports::LaundryCostSummary.

    # NOTE: standard washing-cost rates are managed per towel type, nested
    # under towel_types above — there is no standalone rate-management page.

    namespace :reports do
      get "branch_consumption", to: "branch_consumption#index"
      get "cost_summary",       to: "cost_summary#index"
    end
  end

  # ── Performance Evaluation ────────────────────────────────────────────────
  namespace :performance do
    root to: "dashboard#index"

    resources :observations do
      collection { get :criteria_options }
    end
    resources :reviews do
      collection do
        get :employee_summary
        get :export_xlsx
        get :export_pdf
        get "employee_summary/export_xlsx", action: :employee_summary_export_xlsx, as: :employee_summary_export_xlsx
        get "employee_summary/export_pdf",  action: :employee_summary_export_pdf,  as: :employee_summary_export_pdf
      end
      member do
        patch :submit
        patch :finalize
      end
    end

    get "reports",       to: "reports#index", as: :reports
    get "reports/trend", to: "reports#trend", as: :trend_report
  end

  # ── Root ──────────────────────────────────────────────────────────────────
  root to: "dashboard#index"
end
