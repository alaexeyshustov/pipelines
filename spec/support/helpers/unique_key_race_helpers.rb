module UniqueKeyRaceHelpers
  def raise_not_unique_on_first_save(model)
    raised = false
    allow(model).to receive(:new).and_wrap_original do |new, *args, &block|
      new.call(*args, &block).tap do |record|
        allow(record).to receive(:save).and_wrap_original do |save, **options|
          next save.call(**options) if raised

          raised = true
          raise ActiveRecord::RecordNotUnique, "UNIQUE constraint failed"
        end
      end
    end
  end
end
