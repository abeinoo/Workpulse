# Generates the route-level baseline of the UI/UX scenario inventory
# (docs/quality/ui-ux-scenario-inventory.md): every application route with its
# domain, its controller's authorization style and the request / system specs
# that reference it.
#
#   RAILS_ENV=test OUT=docs/quality/ui-ux-route-inventory.csv bin/rails runner script/quality/route_inventory.rb
#
# Columns and their limits:
#   controller_auth — CONTROLLER-level, not per action: "pundit" when the
#     controller's source calls authorize / policy_scope anywhere, "custom" when
#     it has another guard (authenticate_device, current_device, require_*,
#     before_action), "none" otherwise. A "pundit" controller can still have an
#     action that authorizes nothing — verify per action before relying on it.
#   request_specs / system_specs / examples — a TEXT match (path helper,
#     controller class or path prefix), so a zero means "verify", not "untested".
# Excluded: framework controllers (FRAMEWORK_PREFIXES — Rails, Active Storage,
# Action Mailbox, Turbo, and Devise's own gem controllers). The application's
# Devise controllers (users/sessions, users/registrations) are app routes and are
# listed. A route whose controller file does not exist is not a row; it is
# counted in the summary ("routes without an app controller").
require Rails.root.join("script/architecture/dependency_inventory").to_s
require "csv"

module QualityTools
  module RouteInventory
    HEADER = %w[domain controller action verb path controller_auth request_specs system_specs examples].freeze
    FRAMEWORK_PREFIXES = %w[rails/ active_storage/ action_mailbox/ turbo/ devise/].freeze

    module_function

    def framework?(controller) = controller.start_with?(*FRAMEWORK_PREFIXES)

    def controller_auth(source)
      if source.match?(/\bauthorize\b|\bpolicy_scope\b/) then "pundit"
      elsif source.match?(/authenticate_device|current_device|require_|before_action/) then "custom"
      else "none"
      end
    end

    # => { rows: [[...HEADER values]], missing: ["controller#action", ...] }
    def build(routes: Rails.application.routes.routes, root: Rails.root)
      specs = Dir[root.join("spec/{requests,system,controllers,features}/**/*_spec.rb")]
              .to_h { |f| [ f.delete_prefix("#{root}/"), File.read(f) ] }
      sources = Hash.new { |h, file| h[file] = File.exist?(root.join(file)) ? File.read(root.join(file)) : nil }
      rows = []
      missing = []
      routes.each do |route|
        controller = route.defaults[:controller]
        action     = route.defaults[:action]
        next unless controller && action
        next if framework?(controller)

        file   = "app/controllers/#{controller}_controller.rb"
        source = sources[file]
        next missing << "#{controller}##{action}" if source.nil?

        path    = route.path.spec.to_s.sub("(.:format)", "")
        helper  = route.name && "#{route.name}_path"
        klass   = "#{controller.camelize}Controller"
        covered = specs.select { |_, src| (helper && src.include?(helper)) || src.include?(klass) || src.include?("\"#{path.split('/:').first}") }.keys
        rows << [ ArchitectureTools::DependencyInventory.domain_of_file(file) || "unmapped", controller, action, route.verb.to_s, path,
                  controller_auth(source),
                  covered.count { |f| f.include?("spec/requests") || f.include?("spec/controllers") },
                  covered.count { |f| f.include?("spec/system") }, covered.first(3).join(" ") ]
      end
      { rows: rows.uniq.sort, missing: missing.uniq.sort }
    end

    def csv(rows) = CSV.generate { |out| out << HEADER; rows.each { |r| out << r } }

    def run!(out)
      result = build
      File.write(out, csv(result[:rows]))
      puts "#{result[:rows].size} routes"
      result[:rows].group_by(&:first).each do |domain, rs|
        puts "#{domain}: #{rs.size} routes, #{rs.count { |r| r[6].zero? && r[7].zero? }} with no request/system spec reference, " \
             "#{rs.map { _1[1] }.uniq.size} controllers"
      end
      puts "routes without an app controller: #{result[:missing].size}#{" (#{result[:missing].join(', ')})" if result[:missing].any?}"
    end
  end
end

# Runs only as the runner's script ($0 is set to it), never when loaded (the spec).
QualityTools::RouteInventory.run!(ENV.fetch("OUT")) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
