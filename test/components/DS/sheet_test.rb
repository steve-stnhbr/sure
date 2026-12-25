require "test_helper"

class DS::SheetTest < ViewComponent::TestCase
  # Turbo caches a page as it was left, and Back restores that copy. A sheet
  # fetched into the page came back with it: stray and non-modal if it was
  # still open, opened again if it had been closed.
  test "a sheet fetched into its frame is left out of Turbo's page cache" do
    vc_test_request.headers["Turbo-Frame"] = "sheet"
    render_inline(DS::Sheet.new(frame: "sheet")) do |sheet|
      sheet.with_header(title: "Money at a glance")
      sheet.with_body { "Four buckets" }
    end

    assert_selector "turbo-frame#sheet > dialog[data-turbo-temporary]"
  end

  # Visited directly, the sheet is the page, and Back has to bring it back.
  test "a sheet rendered as the page stays in the cache" do
    render_inline(DS::Sheet.new(frame: "sheet")) do |sheet|
      sheet.with_header(title: "Money at a glance")
      sheet.with_body { "Four buckets" }
    end

    assert_selector "turbo-frame#sheet > dialog"
    assert_no_selector "dialog[data-turbo-temporary]"
  end

  test "the sheet shares the dialog film" do
    render_inline(DS::Sheet.new(frame: "sheet")) do |sheet|
      sheet.with_header(title: "Money at a glance")
      sheet.with_body { "Four buckets" }
    end

    dialog = page.find("dialog[role=dialog]")
    assert_includes dialog[:"data-controller"], "DS--dialog"
    # The dialog's own reported title association: aria-labelledby points at
    # the header's h2, exactly the way DS::Dialog's auto-header does.
    assert_selector "##{dialog[:"aria-labelledby"]}", text: "Money at a glance"
    assert_selector "button[data-action='DS--dialog#close']", count: 1
  end

  test "the panel docks to the bottom edge, not the viewport center" do
    render_inline(DS::Sheet.new(frame: "sheet")) do |sheet|
      sheet.with_header(title: "Money at a glance")
      sheet.with_body { "Four buckets" }
    end

    outer = page.find("dialog > div")
    assert_includes outer[:class].split, "items-end"
    assert_includes outer[:class].split, "justify-center"

    panel = page.find("[data-ds--dialog-target=content]")
    panel_classes = panel[:class].split
    assert_includes panel_classes, "rounded-t-xl"
    assert_includes panel_classes, "max-h-[85dvh]"
    refute_includes panel_classes, "rounded-xl"
  end

  test "the body rides inside the scrollable sheet area" do
    render_inline(DS::Sheet.new(frame: "sheet")) do |sheet|
      sheet.with_body { "Four buckets" }
    end

    sheet_area = page.find("dialog [data-ds--dialog-target=content] > div")
    assert_includes sheet_area[:class].split, "overflow-auto"
    assert_match /Four buckets/, sheet_area.text
  end
end
