Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  resource :session, only: %i[new create destroy]

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  mount RubyLLM::Monitoring::Engine, at: "/monitoring"
  mount MissionControl::Jobs::Engine, at: "/jobs"

  resources :chats, only: [ :index, :show, :destroy ] do
    collection do
      post :batch
    end
  end
  resources :interviews do
    collection do
      post :batch
      post :export_gist
    end
  end

  resources :emails, only: [ :show ] do
    resources :taggings, only: [ :create, :destroy ]
  end

  resources :documents, only: [ :index, :show ] do
    get :download, on: :member
    resources :duplicates, only: [], controller: "document_duplicates" do
      member do
        patch :confirm
        patch :dismiss
      end
    end
    resources :taggings, only: [ :create, :destroy ]
  end

  get "search", to: "searches#show"
  # One page per fixed tag (Tag::NAMES): /tag_pages/job_application -> TagPages::JobApplicationController.
  namespace :tag_pages do
    Tag::NAMES.each { |name| get name, to: "#{name}#show", as: name }
  end
  resources :tags, only: [ :index ] do
    resources :subtags, only: [ :create ]
  end

  namespace :evaluation do
    root to: "dashboard#show"
    resources :metrics, only: [ :index, :edit, :update, :create, :destroy ] do
      collection do
        post :generate
      end
    end
    resources :prompts, only: [ :index ] do
      collection do
        get :compare
      end
      member do
        post :activate
        post :deactivate
      end
    end
    get "prompts/:id/diff", to: "prompt_diffs#show", as: :prompt_diff
    resources :datasets, only: [] do
      collection do
        post :generate
      end
      member do
        post :resync
      end
    end
    resources :experiments, only: [ :index, :show, :new, :create, :destroy ] do
      member do
        post :improve
        post :activate
        get "compare/:candidate_id", action: :compare, as: :compare
        get :status_frame
        get "metrics/:metric_name", action: :metric_results, as: :metric_results
      end
      collection do
        get :prompt_versions
        get :prompt_content
        post :snapshot_agent_prompt
        post :fork_prompt
      end
    end
  end

  namespace :orchestration do
    resources :schema_builders, only: [] do
      collection do
        post :build
        post :add_property
        post :remove_property
        post :change_type
        post :parse
      end
    end
    resources :agents do
      member do
        patch :toggle
      end
    end
    resources :actions, except: :show
    resources :pipeline_imports, only: [ :create ]
    resources :pipeline_runs, only: [ :index ], controller: "all_pipeline_runs"
    resources :pipelines do
      member do
        post :run
        patch :toggle
        get :export
      end
      collection do
        get :export_all
      end
      resources :pipeline_runs, only: [ :index, :show, :destroy ] do
        member do
          post :resume
        end
      end
      resources :steps, only: [ :create, :update, :destroy ] do
        member do
          patch :move_up
          patch :move_down
          patch :toggle
        end
        resources :step_actions, only: [ :create, :update, :destroy ]
      end
    end
  end

  resources :models, only: [ :index ] do
    collection do
      post :sync
    end
  end

  namespace :settings do
    resources :email_connectors, except: :show do
      member do
        post :test
        post :setup
      end
      collection do
        get :oauth_callback
      end
    end
  end

  get "home", to: "home#index"
  root to: "home#index"

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  # root "posts#index"
end
