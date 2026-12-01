FactoryBot.define do
  factory :employee_request do
    transient do
      business { create(:business) }
    end

    user               { create(:user,   business: business) }
    request_type       { :late_permission }
    requested_for_date { Date.current + 1.day }
    reason             { Faker::Lorem.sentence }
    status             { :pending }
    duration_minutes   { 30 }

    trait :salary_advance do
      request_type { :salary_advance }
      amount       { 1_000.0 }
      reason       { "Emergency medical expense" }
    end

    trait :late_permission do
      request_type     { :late_permission }
      reason           { "Medical appointment in the morning" }
      duration_minutes { 30 }
    end

    trait :early_leave do
      request_type     { :early_leave }
      reason           { "Family obligation requires early departure" }
      duration_minutes { 30 }
    end

    # A fingerprint correction submitted with a correction type and one
    # proposed punch — the shape of every request before the correction type
    # was removed (legacy_punch_correction?). Saved in a non-:create validation
    # context, so the creation-only rules (and the submission snapshot) are
    # skipped, as for the stored legacy requests; callbacks still run.
    trait :punch_correction do
      request_type     { :punch_correction }
      correction_type  { :missing_check_out }
      proposed_time    { "17:00" }
      duration_minutes { nil }
      reason           { "Forgot to clock out" }
      to_create { |request| request.save!(context: :legacy_punch_correction) }
    end

    # A fingerprint correction as submitted today: the work date's attendance /
    # departure times, compared with the record read at submission.
    trait :punch_edit do
      request_type             { :punch_correction }
      duration_minutes         { nil }
      reason                   { "Forgot to punch" }
      requested_check_in_time  { "09:00" }
      requested_check_out_time { "17:00" }
    end

    # A pending request submitted before the "check-out must be after the
    # check-in" creation rule existed. Saved in a non-:create validation
    # context so only on: :create rules are skipped (callbacks still run).
    trait :predating_check_out_order_rule do
      to_create { |request| request.save!(context: :predating_check_out_order_rule) }
    end

    trait :pending do
      status { :pending }
    end

    trait :approved do
      status      { :approved }
      reviewed_at { Time.current }
    end

    trait :rejected do
      status      { :rejected }
      reviewed_at { Time.current }
    end
  end
end
