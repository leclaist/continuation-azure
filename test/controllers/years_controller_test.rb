require "test_helper"

class YearsControllerTest < ActionDispatch::IntegrationTest
  test "GET /:year returns 200 when entries exist" do
    entry = fake_entry(year: 2008)
    svc = fake_drive_service(for_year: [ entry ])
    GoogleDriveService.stub(:new, svc) do
      get year_url(2008)
      assert_response :success
    end
  end

  test "GET /:year groups entries into collapsible months with only the first open" do
    entries = [
      fake_entry(month: 1, day: 3),
      fake_entry(month: 1, day: 19),
      fake_entry(month: 4, day: 2)
    ]
    GoogleDriveService.stub(:new, fake_drive_service(for_year: entries)) do
      get year_url(2008)
    end

    assert_select "details.month", count: 2
    assert_select "details.month#january[open]" do
      assert_select ".month-name", text: "January"
      assert_select ".month-count", text: "2 entries"
      assert_select "ul.entry-list li", count: 2
    end
    assert_select "details.month#april:not([open])" do
      assert_select ".month-count", text: "1 entry"
      assert_select "a[href=?]", entry_path(year: 2008, slug: "apr-02-2008")
    end
  end

  test "GET /:year returns 404 when no entries" do
    svc = fake_drive_service(for_year: [])
    GoogleDriveService.stub(:new, svc) do
      get year_url(2008)
      assert_response :not_found
    end
  end

  test "non-year path returns 404" do
    get "/notayear"
    assert_response :not_found
  end
end
