# The advisory counts for the Subscriptions segment's strip. Each chip answers
# a standing question the page is for, and links the list at the answer:
# which subscriptions raised their price this year, which detected series are
# still waiting on a review, and which subscriptions may just be dead -- no
# payment has landed inside the window, so the household should cancel what
# the account stopped using.
#
# The strip renders what people need deciding, so it only renders when it has
# something to say. The price and stale queries return id sets so the status
# filter can reuse them on the list below.
class RecurringTransaction::SubscriptionAdvisory
  # "Price changed this year" is the window the price-change feed already
  # uses on All bills, so the chip counts the same year a reader of that
  # list would.
  PRICE_CHANGE_WINDOW = 1.year

  # A subscription that nobody paid anything against inside this window is
  # probably cancelled everywhere but here: the cancel-the-card-forgot-the-
  # account gap between the subscriber site and the bank.
  STALE_WINDOW = 90.days

  def initialize(family, user)
    @family = family
    @user = user
  end

  def price_hike_series_ids
    @price_hike_series_ids ||= RecurringPriceChange
      .joins(:recurring_transaction)
      .merge(RecurringTransaction.accessible_by(@user))
      .where(recurring_transactions: { family_id: @family.id, bill_type: "subscription" })
      .where.not(recurring_transactions: { status: "ended" })
      .where("effective_on >= ?", PRICE_CHANGE_WINDOW.ago.to_date)
      .where("new_amount > previous_amount")
      .distinct
      .pluck(:recurring_transaction_id)
      .to_set
  end

  # Detection found something nobody confirmed yet. Series-level review, the
  # same queue the bills overview presents its review strip.
  def unconfirmed_count
    accessible.suggested.not_typed_income.count
  end

  def stale_series_ids
    @stale_series_ids ||= begin
      active_ids = accessible.where(bill_type: "subscription").active.ids
      active_ids - paid_recently_ids(active_ids)
    end.to_set
  end

  private
    def accessible
      @family.recurring_transactions.accessible_by(@user)
    end

    # Any confirmed payment recorded against one of these series inside the
    # window. A subscription paid manually still counts: the question is
    # whether the money is still leaving the house.
    def paid_recently_ids(series_ids)
      RecurringAllocation.confirmed
        .joins(recurring_occurrence: :recurring_transaction)
        .where(recurring_transactions: { family_id: @family.id, bill_type: "subscription", id: series_ids })
        .where("recurring_allocations.paid_on >= ?", STALE_WINDOW.ago.to_date)
        .distinct
        .pluck("recurring_transactions.id")
    end
end
