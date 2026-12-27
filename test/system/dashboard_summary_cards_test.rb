require "application_system_test_case"

# The four compact summary cards: the subscription (Abos) cost, the bills due
# inside the upcoming window, the next pay period's income plan, and the
# signed-in user's FIRE progress. Each is family- or user-bound data above
# card form: a card renders when its source of truth exists and stays out of
# the way otherwise, so the assertions are presence and absence, with the
# number math owned by the models' own suites.
class DashboardSummaryCardsTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
  end

  test "shows the family's subscription cost while it has one" do
    @family.recurring_transactions.create!(
      name: "Netflix", account: accounts(:depository),
      amount: 15.99, currency: "USD", bill_type: "subscription",
      expected_day_of_month: 5, anchor_date: Date.current - 1.month,
      last_occurrence_date: Date.current - 30, next_expected_date: Date.current + 5,
      status: "active", manual: true
    )

    sign_in @user
    visit root_path

    assert_selector "[data-testid='subscriptions-summary-section']"
    within "[data-testid='subscriptions-summary-section']" do
      assert_text "Netflix"
      assert_link I18n.t("pages.dashboard.subscriptions_summary.see_all")
    end
  end

  test "stays out of the way without subscriptions, bills due, income or a plan" do
    sign_in @user
    visit root_path

    assert_no_selector "[data-testid='subscriptions-summary-section']"
    assert_no_selector "[data-testid='upcoming-bills-section']"
    assert_no_selector "[data-testid='paycheck-plan-section']"
    assert_no_selector "[data-testid='financial-independence-section']"
  end

  test "shows the open bills due inside the next days" do
    bill = @family.recurring_transactions.create!(
      name: "Village power", account: accounts(:depository),
      amount: 85.00, currency: "USD", bill_type: "bill",
      expected_day_of_month: (Date.current + 2).day, anchor_date: Date.current + 2,
      last_occurrence_date: Date.current - 28, next_expected_date: Date.current + 2,
      status: "active", manual: true
    )
    RecurringTransaction::OccurrenceGenerator.new(bill).generate!

    sign_in @user
    visit root_path

    assert_selector "[data-testid='upcoming-bills-section']"
    within "[data-testid='upcoming-bills-section']" do
      assert_text "Village power"
      assert_link I18n.t("pages.dashboard.upcoming_bills.see_all")
    end
  end

  test "shows the income plan when a payday is declared" do
    payday = Date.current + 3
    income = @family.recurring_transactions.create!(
      name: "Monthly Pay", account: accounts(:depository),
      amount: -3000.00, currency: "USD", bill_type: "income",
      expected_day_of_month: payday.day, anchor_date: payday,
      last_occurrence_date: payday - 1.month, next_expected_date: payday,
      status: "active", manual: true
    )
    RecurringTransaction::OccurrenceGenerator.new(income).generate!

    # Due inside the bridge period (the window before the first payday) so the
    # card names it as what the cash on hand has to cover.
    bill = @family.recurring_transactions.create!(
      name: "Village power", account: accounts(:depository),
      amount: 85.00, currency: "USD", bill_type: "bill",
      expected_day_of_month: (Date.current + 1).day, anchor_date: Date.current + 1,
      last_occurrence_date: Date.current - 30, next_expected_date: Date.current + 1,
      status: "active", manual: true
    )
    RecurringTransaction::OccurrenceGenerator.new(bill).generate!

    sign_in @user
    visit root_path

    assert_selector "[data-testid='paycheck-plan-section']"
    within "[data-testid='paycheck-plan-section']" do
      assert_text "Village power"
      assert_link I18n.t("pages.dashboard.paycheck_plan.see_all")
    end
  end

  test "shows the financial independence progress once a plan exists" do
    RetirementPlan.create!(
      user: @user, mode: "fire", safe_withdrawal_rate: 0.04,
      expected_annual_return: 0.06, inflation_rate: 0.025, end_age: 65,
      return_volatility: 0.12, success_target: 0.9
    )

    sign_in @user
    visit root_path

    assert_selector "[data-testid='financial-independence-section']"
    within "[data-testid='financial-independence-section']" do
      assert_link I18n.t("pages.dashboard.financial_independence.see_plan")
    end
  end
end
