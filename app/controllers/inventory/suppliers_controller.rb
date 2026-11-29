class Inventory::SuppliersController < Inventory::BaseController
  def index
    authorize Supplier
    @suppliers = policy_scope(Supplier).ordered
  end

  def show
    @supplier = find_supplier
    authorize @supplier
    # Only receipts the viewer may see — same business and warehouse scope as
    # the receipts themselves (SEC-P6-3).
    @recent_receipts = policy_scope(GoodsReceipt).where(supplier: @supplier).recent.includes(:warehouse).limit(10)
  end

  def new
    @supplier = current_user.business.suppliers.build
    authorize @supplier
  end

  def create
    @supplier = current_user.business.suppliers.build(supplier_params)
    authorize @supplier
    if @supplier.save
      redirect_to inventory_supplier_path(@supplier), notice: t("inventory.suppliers.created")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @supplier = find_supplier
    authorize @supplier
  end

  def update
    @supplier = find_supplier
    authorize @supplier
    if @supplier.update(supplier_params)
      redirect_to inventory_supplier_path(@supplier), notice: t("inventory.suppliers.updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @supplier = find_supplier
    authorize @supplier
    if @supplier.destroy
      redirect_to inventory_suppliers_path, notice: t("inventory.suppliers.destroyed")
    else
      redirect_to inventory_suppliers_path, alert: @supplier.errors.full_messages.to_sentence
    end
  end

  private

  # Catalogue access (2026-11-29): the resource's own View / Manage permission
  # admits this screen without the inventory gate; each action still authorizes.
  def admitted_without_inventory_view? = policy(Supplier).index?

  def find_supplier
    policy_scope(Supplier).find(params[:id])
  end

  def supplier_params
    params.require(:supplier).permit(
      :name, :primary_mobile, :secondary_mobile,
      :latitude, :longitude, :address, :notes
    )
  end
end
