require "application_system_test_case"

# Privacy mode is a client-side feature (a `privacy-mode` class on <html>,
# driven by localStorage and blurred via CSS), and the money strip keeps its
# four bucket amounts in a `title` tooltip -- which the browser draws on
# hover straight from the raw attribute, so the blur filter can never hide
# it. The contract under test: activation stashes every titled
# `.privacy-sensitive` element in `data-privacy-title` and removes `title`,
# deactivation restores it, and a reload with the flag on reaches its first
# paint with the tooltip already gone. The strip's page here is the bucket
# breakdown (GET /money_buckets): the action assigns the family's bucket for
# the request, so the sidebar strip renders its amounts tooltip there.
class PrivacyModeTest < ApplicationSystemTestCase
  setup do
    ensure_tailwind_build

    user = users(:empty)
    @family = user.family
    @amount = 12_345
    @family.accounts.create!(
      name: "Checking", currency: "USD", balance: @amount,
      accountable: Depository.new
    )
    # The strip renders in the signed in user's locale, and its amounts
    # formatting ("$12,345" vs "12.345 $") must match the one this test's
    # in-process expected string computes, so pin both to English.
    user.update!(locale: "en")
    sign_in user
    visit money_buckets_path
  end

  test "toggling privacy mode hides and restores the strip's amounts tooltip" do
    title = strip_state
    assert_includes title["title"], formatted_amount,
                    "the strip's tooltip carries the family's buckets"

    toggle_privacy_mode
    assert page.evaluate_script("document.documentElement.classList.contains('privacy-mode')"),
           "the toggle did not add the privacy-mode class"

    hidden = strip_state
    assert_nil hidden["title"], "privacy mode: the strip still shows a hovering title"
    assert_equal title["title"], hidden["stashed"],
                 "the title must be stashed, so it can be restored on deactivation"

    toggle_privacy_mode
    restored = strip_state
    assert_equal title["title"], restored["title"],
                 "turning privacy mode off must put the tooltip back"
    assert_nil restored["stashed"], "the stash attribute was not cleaned up"
  end

  test "a reload with privacy mode on starts with the amounts tooltip gone" do
    original = strip_state["title"]

    toggle_privacy_mode
    visit money_buckets_path

    reloaded = strip_state
    assert page.evaluate_script("document.documentElement.classList.contains('privacy-mode')"),
           "the stored flag did not re-apply the privacy-mode class"
    assert_nil reloaded["title"],
               "a reload leaked the strip's amounts back into the title"
    assert_equal original, reloaded["stashed"],
                 "the pre-paint guard must stash the same tooltip the controller uses"

    toggle_privacy_mode
    assert_equal original, strip_state["title"],
                 "the stash from the pre-paint guard was not restored"
  end

  private
    # The strip's segmented bar: the titled `.privacy-sensitive` element whose
    # title carries the four bucket amounts.
    def strip_state
      page.evaluate_script(<<~JS)
        (() => {
          const bar = document.querySelector("[data-testid='money-bucket-strip'] .privacy-sensitive");
          return { title: bar.getAttribute("title"), stashed: bar.getAttribute("data-privacy-title") };
        })()
      JS
    end

    # The topbar button the controller listens on (the mobile-topnav copy is
    # hidden at this desktop viewport).
    def toggle_privacy_mode
      all("[data-privacy-mode-target='toggle']").find(&:visible?).click
    end

    def formatted_amount
      ApplicationController.helpers.format_money(Money.new(@amount, "USD"), precision: 0)
    end
end
