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
#   until_income -- The near-term judgment call the family makes: what is
#                  owed strictly BEFORE the next planned income lands (an
#                  active typed-income occurrence still to arrive, snoozes
#                  ahead), a window that can outspan the month when the
#                  paycheck comes after month end. Zero, with no horizon
#                  date, when the family has no upcoming income to aim at.
#
# The income occurrence that anchors the until_income window is itself
# never money owed, and it is counted solely for its date, not its amount.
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
  # until_income follows available, the question it answers: given what is
  # in hand, what has to come out of it before the family's money comes in
  # again? scheduled then keeps its month-window role after it, so the two
  # obligation horizons stay adjacent, and free_to_use stays last as the
  # remainder.
  KEYS = %i[available until_income scheduled being_saved free_to_use].freeze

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

  def until_income
    @until_income ||= build_until_income
  end

  # The date the until_income bucket is judged against: the family's next
  # planned income, or nil when nothing is coming (no active income series,
  # or its occurrences are all in the past). Surfaces render the amount and
  # this date together, so the figure reads as "this far" rather than alone.
  def next_income_on
    @next_income_on ||= build_next_income_on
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
      open_bills_due_between(as_of, month_end)
    end

    def build_until_income
      horizon = next_income_on
      return zero if horizon.nil?

      # Strictly before the horizon: a bill due the day the income lands rides
      # on that income, so it is not money the family must find before then.
      # An income due today already pays the day's bills, hence the -1 day.
      open_bills_due_between(as_of, horizon - 1.day)
    end

    def open_bills_due_between(from_date, to_date)
      occurrences = family.recurring_occurrences
            .open_status
            .joins(:recurring_transaction)
            # RecurringTransaction.bills is the app's own definition of what an
            # open obligation is -- every active outflow owed to someone, which
            # by the same rule as the Bills page covers bills, subscriptions and
            # installments alike, while income and internal transfers stay out.
            .merge(RecurringTransaction.bills)
            .where("#{RecurringOccurrence::EFFECTIVE_DUE_ON_SQL} BETWEEN ? AND ?", from_date, to_date)
            .includes(:recurring_transaction)
            .to_a

      RecurringOccurrence.preload_confirmed_allocated(occurrences)

      occurrences.reduce(zero) do |total, occurrence|
        total + convertible(occurrence.remaining_amount_money)
      end
    end

    # The family's earliest still-to-land income occurrence: the horizon
    # until_income is judged against. EFFECTIVE_DUE (a snooze pushes a date
    # forward, but never backward past its due day) decides what still counts.
    def build_next_income_on
      family.recurring_occurrences
            .open_status
            .joins(:recurring_transaction)
            .merge(RecurringTransaction.active.typed_income)
            .where("#{RecurringOccurrence::EFFECTIVE_DUE_ON_SQL} >= ?", as_of)
            .order(Arel.sql(RecurringOccurrence::EFFECTIVE_DUE_ON_SQL))
            .pick(Arel.sql(RecurringOccurrence::EFFECTIVE_DUE_ON_SQL))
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
