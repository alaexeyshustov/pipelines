module UI
  class LegacySidebarComponent < ViewComponent::Base
    NavItem = Data.define(:label, :path, :exact) do
      def initialize(label:, path:, exact: false) = super
    end

    NavGroup = Data.define(:label, :items)

    def initialize(current_path:, user: nil)
      @current_path = current_path
      @user = user
    end

    def sign_out_path
      helpers.main_app.session_path
    end

    def nav_groups
      [ llm_nav_group, evaluation_nav_group, mails_nav_group, orchestration_nav_group, settings_nav_group ]
    end

    def root_path
      helpers.main_app.root_path
    end

    def group_open?(group)
      group.items.any? { |item| current_path_matches?(item.path) }
    end

    def active?(item)
      item.exact ? @current_path.chomp("/") == item.path : current_path_matches?(item.path)
    end

    private

    def llm_nav_group
      ma = helpers.main_app
      NavGroup.new(label: "LLM", items: [
        NavItem.new(label: "Chats",      path: ma.chats_path),
        NavItem.new(label: "Models",     path: ma.models_path),
        NavItem.new(label: "Monitoring", path: "/monitoring")
      ])
    end

    def evaluation_nav_group
      ma = helpers.main_app
      NavGroup.new(label: "Evaluation", items: [
        NavItem.new(label: "Dashboard",   path: ma.evaluation_root_path, exact: true),
        NavItem.new(label: "Experiments", path: ma.evaluation_experiments_path),
        NavItem.new(label: "Metrics",     path: ma.evaluation_metrics_path),
        NavItem.new(label: "Prompts",     path: ma.evaluation_prompts_path)
      ])
    end

    def mails_nav_group
      ma = helpers.main_app
      NavGroup.new(label: "Mails", items: [
        NavItem.new(label: "Interviews", path: ma.interviews_path),
        NavItem.new(label: "Tags",       path: ma.tags_path),
        NavItem.new(label: "Search",     path: ma.search_path),
        NavItem.new(label: "Emails",     path: ma.emails_path),
        NavItem.new(label: "Documents",  path: ma.documents_path),
        *tag_page_items
      ])
    end

    def tag_page_items
      ma = helpers.main_app
      Tag::NAMES.map { |name| NavItem.new(label: name.humanize, path: ma.public_send(:"tag_pages_#{name}_path")) }
    end

    def orchestration_nav_group
      ma = helpers.main_app
      NavGroup.new(label: "Orchestration", items: [
        NavItem.new(label: "Pipelines",     path: ma.orchestration_pipelines_path),
        NavItem.new(label: "Actions",       path: ma.orchestration_actions_path),
        NavItem.new(label: "Agents",        path: ma.orchestration_agents_path),
        NavItem.new(label: "Pipeline Runs", path: ma.orchestration_pipeline_runs_path)
      ])
    end

    def settings_nav_group
      ma = helpers.main_app
      NavGroup.new(label: "Settings", items: [
        NavItem.new(label: "Email Connectors", path: ma.settings_email_connectors_path),
        NavItem.new(label: "Jobs",             path: "/jobs")
      ])
    end

    def current_path_matches?(path)
      @current_path == path || @current_path.start_with?("#{path}/")
    end
  end
end
