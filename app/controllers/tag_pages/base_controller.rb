module TagPages
  class BaseController < ApplicationController
    class_attribute :tag_name, instance_writer: false

    helper_method :interview_columns?

    def show
      @tag = Tag.find_by(name: tag_name)
      @filter = FilterForm.new(params.permit(:q, :subtag, :type, :from, :to))
      @subtags = @tag ? @tag.subtags.order(:name) : []
      @rows = Search.call(tag: @tag, filter: @filter).rows
    end

    private

    def interview_columns?
      false
    end
  end
end
