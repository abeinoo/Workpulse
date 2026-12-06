# The main navigation as a user reaches it: the Menu screen and the Menu
# screen of every module it links to. Below 1024px these replace the former
# labelled drawer; they render from the same MainNavHelper definition (and
# permission checks) as the desktop icon rail and section navigation.
module MainNavigationHelpers
  MENU_GRID = '[data-testid="menu-grid"]'.freeze

  # HTML of the Menu plus each module screen it opens, concatenated. Leaves
  # `response` at the last screen fetched.
  def main_nav_html
    get menu_path
    html = response.body
    module_screens(html).each do |path|
      get path
      html += response.body
    end
    html
  end

  # Every destination of the main navigation: Menu cards that lead straight to
  # a page, and every row of the module screens.
  def main_nav_hrefs(html = main_nav_html)
    doc = Nokogiri::HTML(html)
    doc.css("#{MENU_GRID} a, a.app-menu__row").filter_map { |a| a["href"] }
       .reject { |href| href.start_with?("/menu/") }.uniq
  end

  def main_nav_link?(html, path)
    main_nav_hrefs(html).include?(path)
  end

  # Module card labels of the Menu screen, in order.
  def main_nav_module_labels(html)
    Nokogiri::HTML(html).css("#{MENU_GRID} .app-menu__card-label").map { |node| node.text.strip }
  end

  private

  def module_screens(html)
    Nokogiri::HTML(html).css("#{MENU_GRID} a").filter_map { |a| a["href"] }.select { |href| href.start_with?("/menu/") }
  end
end

RSpec.configure { |config| config.include MainNavigationHelpers, type: :request }
