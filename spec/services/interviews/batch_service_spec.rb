require "rails_helper"

RSpec.describe Interviews::BatchService do
  describe "#call" do
    context "when action is delete" do
      it "destroys exactly the selected records and leaves others untouched" do
        doomed = create_list(:interview, 2)
        kept   = create(:interview, company: "Kept Corp")

        result = described_class.new(ids: doomed.map(&:id), batch_action: "delete").call

        expect(result.ok?).to be true
        expect(result.message).to eq("Deleted 2 record(s).")
        expect(Interview.all).to contain_exactly(kept)
      end
    end

    context "when no ids are provided" do
      it "returns a failure result" do
        result = described_class.new(ids: [], batch_action: "delete").call

        expect(result.ok?).to be false
        expect(result.message).to eq("No records selected.")
      end
    end

    context "when action is unknown" do
      it "returns a failure result" do
        result = described_class.new(ids: [ 1 ], batch_action: "bogus").call

        expect(result.ok?).to be false
        expect(result.message).to eq("Unknown batch action.")
      end
    end

    context "when action is merge" do
      def day(offset) = Date.new(2026, 3, 1) + offset

      it "refuses to merge fewer than two records and changes nothing" do
        only = create(:interview, status: "rejected")

        result = described_class.new(ids: [ only.id ], batch_action: "merge").call

        expect(result.ok?).to be false
        expect(result.message).to eq("Select at least 2 records to merge.")
        expect(only.reload.status).to eq("rejected")
      end

      it "merges exactly two records into the earliest applied one" do
        oldest = create(:interview, company: "Oldest", applied_at: day(0), status: "pending_reply")
        newest = create(:interview, company: "Newest", applied_at: day(5), status: "offer_received")

        result = described_class.new(ids: [ newest.id, oldest.id ], batch_action: "merge").call

        expect([ result.ok?, result.message ]).to eq([ true, "Merged 2 record(s) into one." ])
        expect(Interview.all).to contain_exactly(oldest)
        expect(oldest.reload).to have_attributes(company: "Oldest", status: "offer_received")
      end

      it "reports the number of selected records and leaves unselected ones alone" do
        selected = create_list(:interview, 3)
        bystander = create(:interview, company: "Bystander")

        result = described_class.new(ids: selected.map(&:id), batch_action: "merge").call

        expect(result.message).to eq("Merged 3 record(s) into one.")
        expect(Interview.where(id: selected.map(&:id)).count).to eq(1)
        expect(Interview.exists?(bystander.id)).to be true
      end

      it "keeps the highest-priority status" do
        statuses = %w[rejected offer_received pending_reply having_interviews]
        records = statuses.each_with_index.map { |status, i| create(:interview, status:, applied_at: day(i)) }

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("offer_received")
      end

      it "ranks having_interviews above pending_reply and rejected" do
        records = %w[rejected having_interviews pending_reply].each_with_index.map do |status, i|
          create(:interview, status:, applied_at: day(i))
        end

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("having_interviews")
      end

      it "ranks pending_reply above rejected" do
        records = %w[rejected pending_reply].each_with_index.map do |status, i|
          create(:interview, status:, applied_at: day(i))
        end

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("pending_reply")
      end

      it "ranks an unrecognised status with rejected, below every known active status" do
        records = %w[legacy offer_received].each_with_index.map { |status, i| create(:interview, status:, applied_at: day(i)) }

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("offer_received")
      end

      it "ranks an unrecognised status below pending_reply" do
        records = %w[legacy pending_reply].each_with_index.map { |status, i| create(:interview, status:, applied_at: day(i)) }

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("pending_reply")
      end

      it "treats an unrecognised status as tied with rejected, so the earliest record wins" do
        records = %w[legacy rejected].each_with_index.map { |status, i| create(:interview, status:, applied_at: day(i)) }

        described_class.new(ids: records.map(&:id), batch_action: "merge").call

        expect(records.first.reload.status).to eq("legacy")
      end

      it "collects the distinct interview dates in ascending order across all records" do
        first = create(:interview, applied_at: day(0), first_interview_at: day(9), second_interview_at: day(3))
        second = create(:interview, applied_at: day(1), first_interview_at: day(3), third_interview_at: day(6))

        described_class.new(ids: [ first.id, second.id ], batch_action: "merge").call

        expect(first.reload).to have_attributes(
          first_interview_at: day(3), second_interview_at: day(6),
          third_interview_at: day(9), fourth_interview_at: nil
        )
      end

      it "clears the dates the target had when the merged set is smaller" do
        first = create(:interview, applied_at: day(0), first_interview_at: day(2), fourth_interview_at: day(8))
        second = create(:interview, applied_at: day(1))

        described_class.new(ids: [ first.id, second.id ], batch_action: "merge").call

        expect(first.reload).to have_attributes(
          first_interview_at: day(2), second_interview_at: day(8),
          third_interview_at: nil, fourth_interview_at: nil
        )
      end

      it "keeps only the four earliest dates" do
        first = create(:interview, applied_at: day(0), first_interview_at: day(1), second_interview_at: day(2),
                                   third_interview_at: day(3), fourth_interview_at: day(4))
        second = create(:interview, applied_at: day(1), first_interview_at: day(5), second_interview_at: day(0))

        described_class.new(ids: [ first.id, second.id ], batch_action: "merge").call

        expect(first.reload).to have_attributes(
          first_interview_at: day(0), second_interview_at: day(1),
          third_interview_at: day(2), fourth_interview_at: day(3)
        )
      end
    end
  end
end
