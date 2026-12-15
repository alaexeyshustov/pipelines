# GH #398: files whose text extraction failed are remembered (see Document::FailedFiles) so later runs skip them
# instead of downloading and OCR-ing them again.
class CreateDocumentExtractionFailures < ActiveRecord::Migration[8.1]
  def change
    create_table :document_extraction_failures do |t|
      t.string :source, null: false
      t.string :source_key, null: false
      t.string :version
      t.string :filename, null: false
      t.string :error_class, null: false
      t.text :message
      t.boolean :permanent, null: false, default: false
      t.integer :attempts, null: false, default: 1
      t.timestamps
    end
    add_index :document_extraction_failures, %i[source source_key], unique: true
  end
end
