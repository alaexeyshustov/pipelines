module RakeTaskHelpers
  def load_rake_task(task_name)
    Rails.application.load_tasks unless Rake::Task.task_defined?(task_name)
    Rake::Task[task_name].reenable
  end
end
