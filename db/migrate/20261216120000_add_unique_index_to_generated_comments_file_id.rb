# Both production sites now share one database, so two of them can generate
# comments for the same entry at the same moment. The model's uniqueness
# validation can't stop that race; this index makes the database refuse the
# second row (CommentGeneratorService then updates the first instead).
class AddUniqueIndexToGeneratedCommentsFileId < ActiveRecord::Migration[8.1]
  def up
    # Keep only the newest row per entry before the index can be added.
    execute <<~SQL
      DELETE FROM generated_comments
      WHERE id NOT IN (SELECT MAX(id) FROM generated_comments GROUP BY file_id)
    SQL
    add_index :generated_comments, :file_id, unique: true
  end

  def down
    remove_index :generated_comments, :file_id
  end
end
