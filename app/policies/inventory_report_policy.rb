# The ONE gate of the inventory reports, their exports and the Inventory
# Overview (/inventory), owner decision 2026-11-28: view_inventory_reports,
# and nothing else. view_inventory and manage_inventory never open them.
# Used by Inventory::ReportsController, Inventory::DashboardController and
# the inventory menu (WorkspaceHelper) alike, so the menu cannot show a report
# the server refuses, or hide one it serves. Which warehouses a report covers
# is view_inventory_reports' own warehouse scope
# (Inventory::WarehousePermissions::REPORTS). Headless: authorize :inventory_report, :access?
#
# Exports (I3, 2026-11-28): the Stock Movement and Branch Comparison exports
# need view_inventory_reports AND export_reports; they cover the same rows as
# the screen (view_inventory_reports' warehouse scope). The Stock Count CSV is
# an operational worksheet, not a report export (StockCountPolicy#show?).
class InventoryReportPolicy < ApplicationPolicy
  def access? = can?(:view_inventory_reports)
  def export? = access? && can?(:export_reports)
end
