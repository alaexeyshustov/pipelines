import tseslint from 'typescript-eslint';
import prettier from 'eslint-config-prettier';

// Specs check results in the browser; only these files may run Rails (see e2e/README.md).
const E2E_PROCESS_RUNNERS = [
  'e2e/support/database.ts',
  'e2e/auth.setup.ts',
  'e2e/auth.teardown.ts',
];

export default tseslint.config(
  { ignores: ['app/assets/**'] },
  {
    // project: true picks the nearest tsconfig.json: the root one for app/javascript, e2e/tsconfig.json for e2e.
    files: ['app/javascript/**/*.ts', 'e2e/**/*.ts'],
    languageOptions: {
      parserOptions: {
        project: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
  },
  tseslint.configs.recommended,
  prettier,
  {
    rules: {
      // Core best practices
      eqeqeq: ['error', 'always'],
      'no-console': 'warn',
      'no-alert': 'error',

      // Override recommended: ignore args/vars prefixed with _ (Stimulus pattern)
      '@typescript-eslint/no-unused-vars': [
        'error',
        { argsIgnorePattern: '^_', varsIgnorePattern: '^_' },
      ],
      // Enforce `import type` for type-only imports
      '@typescript-eslint/consistent-type-imports': [
        'error',
        { prefer: 'type-imports', fixStyle: 'inline-type-imports' },
      ],
      // Type-checked: prefer ?. over &&-based null guards
      '@typescript-eslint/prefer-optional-chain': 'error',
      // Type-checked: prefer ?? over || for nullish coalescing
      '@typescript-eslint/prefer-nullish-coalescing': 'error',
    },
  },
  {
    files: ['e2e/**/*.ts'],
    ignores: E2E_PROCESS_RUNNERS,
    rules: {
      'no-restricted-imports': [
        'error',
        {
          paths: ['child_process', 'node:child_process'].map((name) => ({
            name,
            message:
              'Check results in the browser; reset data with e2e/support/database.ts.',
          })),
        },
      ],
    },
  },
);
