import { execFileSync } from 'node:child_process';

// The only module, with auth.setup.ts and auth.teardown.ts, that may run Rails: ESLint forbids child_process in the
// other e2e files. It exports named setup steps, never a general runner, so specs check results in the browser and
// not in the database.

// Without ADMIN_EMAIL the seeds create no login user, and nothing here would remove one.
const {
  ADMIN_EMAIL: _email,
  ADMIN_PASSWORD: _password,
  ...seedEnv
} = process.env;

const rails = (...args: string[]) => {
  execFileSync('bin/rails', args, {
    env: { ...seedEnv, RAILS_ENV: 'test' },
    stdio: 'pipe',
  });
};

// Rows the seeds and the runs commit; RSpec's transactional fixtures would not remove them.
const RESET = [
  'Embedding',
  'Tagging',
  'Document',
  'Email',
  'Email::SyncCursor',
  'Orchestration::ActionRun',
  'Orchestration::PipelineRun',
  'Orchestration::StepAction',
  'Orchestration::Step',
  'Orchestration::Pipeline',
  'Orchestration::Action',
  'Orchestration::Agent',
  'Evaluation::Dataset',
  'Subtag',
  'Tag',
  // Written by the LLM calls of a run; the RSpec usage specs count these rows.
  'RubyLLM::ActiveRecord::Usage',
  'RubyLLM::Monitoring::Event',
]
  .map((model) => `${model}.destroy_all`)
  .join(';');

/** Removes what the seeds and earlier runs left behind. */
export const cleanUp = () => rails('runner', RESET);

/** Starts from an empty, freshly seeded test database. */
export const resetAndSeed = () => {
  cleanUp();
  rails('db:seed');
};
