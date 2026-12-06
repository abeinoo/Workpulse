# Mobile app Menu — the screen the bottom bar's grid icon opens (<1024px),
# and the Menu screen of each module with more than one page.
#
# Navigation only: the modules and links come from MainNavHelper, the same
# permission-filtered definition the desktop rail and section navigation
# render. Nothing here grants access — every destination keeps its own
# authorization. A module the user cannot see (or one without a screen of its
# own) is not found, so the URL never reveals what exists.
class MenuController < ApplicationController
  before_action :authenticate_user!

  def show
    @modules = helpers.nav_menu_modules
  end

  def section
    @module = helpers.nav_menu_module(params[:section])
    raise ActionController::RoutingError, "Not Found" unless @module
  end
end
