class EmailsController < ApplicationController
  def index
    @pagy, @emails = pagy(:offset, Email.order(date: :desc, id: :desc))
  end

  def show
    @email = Email.find(params[:id])
    @taggings = @email.taggings.includes(:tag, :subtag).order(:id)
    @tags = Tag.includes(:subtags).order(:id)
  end
end
