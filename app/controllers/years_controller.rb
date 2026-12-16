class YearsController < ApplicationController
  def show
    @year = params[:year].to_i
    @entries = GoogleDriveService.new.files_for_year(@year)

    return render plain: "Year not found", status: :not_found if @entries.empty?

    # Entries arrive sorted by date, so group_by keeps months in order.
    @entries_by_month = @entries.group_by { |entry| entry.date.beginning_of_month }
  end
end
