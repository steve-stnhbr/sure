# Money at a glance for one family, as the flat monetr-style buckets that the
# global layout's desktop popover and mobile sheet (built by later waves) will
# render around these values:
#
#   available   -- Liquid net cash, exactly the dashboard's net-cash figure:
#                  BalanceSheet#net_cash over the current user's chosen
#                  net-cash accounts (so a user whose checking is shared out
#                  sees the same figure both places).
#   scheduled   -- What is still owed on the family's recurring bills AND
#                  subscriptions, due from `as_of` through the end of its
#                  month, minus what has already been paid on each occurrence.
#   being_saved -- Money earmarked for goals, using Goal's own live backing
#                  math.
#   free_to_use -- available minus scheduled minus being_saved, clamped at
#                  zero: a bucket breakdown never overdraws the family.
#
# Read-only PORO, scoped to one `Family`: every bucket is computed from
# that family's own rows only (never a global query). Cross-currency sums
# use the shared ExchangeRate plumbing, which may fetch and store a missing
# rate -- the same trade BalanceSheet's own figures make -- but the PORO
# itself never writes or invalidates family data, so later waves can hold a
# whole breakdown in Rails.cache under a key built like
# `family.build_cache_key("money_bucket/#{Current.user&.id}", invalidate_on_data_updates: true)`
# (user-scoped for the net-cash account preference). No caching happens here.
#
# being_saved choice of meaning: Goal#current_balance -- the live earmark share
# with pooled allocations and the pro-rata shared-pool haircut the goals ring
# and the plan hub already read -- is the running allocation the Goal model
# uses for progress, so this sums it over every goal still claiming accounts.
# Goals whose currency differs from the family's stay out of the figure, the
# same way Goal.summary_for treats a mixed-currency goal list.
class Money::Bucket
  KEYS = %i[available scheduled being_saved free_to_use].freeze

  attr_reader :family, :as_of

  def self.for(family, as_of: Date.current)
    new(family, as_of: as_of)
  end

  def initialize(family, as_of: Date.current)
    @family = family
    @as_of = as_of
  end

  def currency
    family.currency
  end

  def available
    @available ||= balance_sheet.net_cash(net_cash_accounts)
  end

  def scheduled
    @scheduled ||= build_scheduled
  end

  def being_saved
    @being_saved ||= build_being_saved
  end

  def free_to_use
    @free_to_use ||= [ available - scheduled - being_saved, zero ].max
  end

  def total
    available
  end

  # Ordered [key, amount] pairs, available first and free_to_use last, ready
  # for segment rendering in the layout surfaces.
  def to_a
    KEYS.map { |key| [ key, public_send(key) ] }
  end

  private
    def month_end
      as_of.end_of_month
    end

    def balance_sheet
      @balance_sheet ||= family.balance_sheet
    end

    def net_cash_accounts
      balance_sheet.net_cash_accounts(account_ids: Current.user&.net_cash_account_ids)
    end

    def zero
      @zero ||= Money.new(0, currency)
    end

    def build_scheduled
      occurrences = family.recurring_occurrences
            .open_status
            .joins(:recurring_transaction)
            # RecurringTransaction.bills is the app's own definition of what an
            # open obligation is -- every active outflow owed to someone, which
            # by the same rule as the Bills page covers bills, subscriptions and
            # installments alike, while income and internal transfers stay out.
            .merge(RecurringTransaction.bills)
            .where("#{RecurringOccurrence::EFFECTIVE_DUE_ON_SQL} BETWEEN ? AND ?", as_of, month_end)
            .includes(:recurring_transaction)
            .to_a

      RecurringOccurrence.preload_confirmed_allocated(occurrences)

      occurrences.reduce(zero) do |total, occurrence|
        total + convertible(occurrence.remaining_amount_money)
      end
    end

    def build_being_saved
      goals = family.goals.where.not(state: Goal::RELEASED_STATES)
                          .includes(:goal_accounts, :linked_accounts)
                          .to_a
      return zero if goals.empty?

      pooled_allocations = Goal.pooled_allocations_for(family)
      market_flows = Goal.market_flows_for(family)
      converter = Goal::CurrencyConverter.new

      earmarked = goals.sum do |goal|
        next 0.to_d unless goal.currency == currency

        goal.pooled_allocations = pooled_allocations
        goal.market_flows = market_flows
        goal.currency_converter = converter
        goal.current_balance.to_d
      end

      Money.new(earmarked, currency)
    end

    def convertible(money)
      money.exchange_to(currency)
    rescue Money::ConversionError
      # An occurrence whose currency has no exchange rate contributes nothing
      # rather than failing the breakdown, the same trade the bills rollup
      # makes -- there we cannot surface its own "N unconvertible" warning
      # from a global layout popover. The occurrence is not silently treated
      # as free money anywhere else, only in this monetary total.
      zero
    end
end
