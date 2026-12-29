import { expect, test, type Locator } from '@playwright/test';
import { readFileSync } from 'node:fs';

import { nonEmpty } from './support/assertions';
import { cleanUp, resetAndSeed } from './support/database';

const PIPELINE = 'Email Ingestion';
const STEPS = [
  'List emails',
  'Classify emails',
  'Embed emails',
  'Ingest attachments',
  'Classify documents',
  'Embed documents',
];
const DATE_FROM = '2026-11-01';
const DATE_TO = '2026-11-06';
const OLLAMA_BASE = (
  process.env.OLLAMA_API_BASE ?? 'http://localhost:11434/v1'
).replace(/\/v1\/?$/, '');
const MODELS = [
  process.env.OLLAMA_TEST_MODEL ?? 'qwen3:8b',
  process.env.OLLAMA_DECISION_MODEL ?? 'clef-flash',
  process.env.EMBEDDING_MODEL ?? 'qwen3-embedding:0.6b',
]
  .map((model) => model.replace(/^ollama\//, ''))
  .map((model) => (model.includes(':') ? model : `${model}:latest`));

type FixtureMessage = {
  subject: string;
  date: string;
  attachments?: { filename: string }[];
};
type Mailbox = Record<'gmail' | 'yahoo', { messages: FixtureMessage[] }>;

// The run lists mail from DATE_FROM to the end of DATE_TO, both mailboxes; the server reads the same file.
const mailbox = JSON.parse(
  readFileSync('e2e/fixtures/mailbox.json', 'utf-8'),
) as Mailbox;
const MESSAGES = [...mailbox.gmail.messages, ...mailbox.yahoo.messages].filter(
  ({ date }) => {
    const day = date.slice(0, 10);
    return day >= DATE_FROM && day <= DATE_TO;
  },
);

type StepOutput = {
  tagged?: number[];
  embedded?: number[];
  failed?: unknown[];
};

const missingModels = async (): Promise<string | null> => {
  try {
    const response = await fetch(`${OLLAMA_BASE}/api/tags`);
    const { models } = (await response.json()) as {
      models: { name: string }[];
    };
    const pulled = models.map(({ name }) => name);
    const missing = MODELS.filter((model) => !pulled.includes(model));
    return missing.length ? `Ollama lacks ${missing.join(', ')}` : null;
  } catch {
    return `Ollama is not reachable at ${OLLAMA_BASE}`;
  }
};

test.describe.configure({ mode: 'serial' });
test.use({ video: 'on' });

test.beforeAll(async () => {
  const reason = await missingModels();
  test.skip(reason !== null, reason ?? '');
  resetAndSeed();
});

test.afterAll(cleanUp);

test.afterEach(async ({ page }) => {
  await page.close();
  await page.video()?.saveAs('tmp/videos/email-ingestion-run.webm');
});

test('runs the email ingestion pipeline from the UI', async ({ page }) => {
  test.setTimeout(15 * 60_000);
  const expectedSubjects = nonEmpty(
    MESSAGES.map(({ subject }) => subject),
    'fixture messages in the date range',
  );

  await page.goto('/orchestration/pipelines');
  await page.getByRole('link', { name: PIPELINE }).click();
  await expect(page.getByRole('heading', { name: PIPELINE })).toBeVisible();

  await page.getByRole('button', { name: 'Run now' }).click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Gmail').check();
  await dialog.getByLabel('Yahoo').check();
  await dialog.locator('#field_date_from').fill(DATE_FROM);
  await dialog.locator('#field_date_to').fill(DATE_TO);
  await dialog.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.getByTestId('notice')).toHaveText(
    'Pipeline run triggered.',
  );

  await page.getByRole('link', { name: 'Run History' }).click();
  await page.getByRole('link', { name: 'Details' }).first().click();
  await expect(page.getByRole('heading', { name: /Run #\d+/ })).toBeVisible();

  // The run page does not refresh itself; reload until the run has finished.
  const header = page.getByTestId('page-header');
  const finished = header
    .getByText('Completed', { exact: true })
    .or(header.getByText('Failed', { exact: true }));
  await expect(async () => {
    await page.reload();
    await expect(finished.first()).toBeVisible({ timeout: 1_000 });
  }).toPass({ timeout: 14 * 60_000, intervals: [5_000] });

  await expect(finished.first()).toHaveText('Completed');
  const steps = page.getByTestId('step-run');
  await expect(steps).toHaveCount(STEPS.length);
  for (const [index, name] of STEPS.entries()) {
    await expect(steps.nth(index).getByTestId('step-name')).toHaveText(name);
    await expect(steps.nth(index)).toContainText('Completed');
  }

  // Model output varies, so the checks follow the status each email got rather than expecting particular tags.
  const outputs = new Map<string, StepOutput>();
  for (const [index, name] of STEPS.entries()) {
    outputs.set(name, await expandOutput(steps.nth(index)));
  }
  await page.waitForTimeout(2_000); // Show the outputs in the video.

  for (const name of STEPS.slice(1)) {
    expect(outputs.get(name)?.failed, `${name}: failed`).toEqual([]);
  }
  const ids = (step: string, key: 'tagged' | 'embedded') =>
    nonEmpty(outputs.get(step)?.[key], `${step}: ${key}`);
  expect(ids('Embed emails', 'embedded')).toHaveLength(
    ids('Classify emails', 'tagged').length,
  );
  expect(ids('Embed documents', 'embedded')).toHaveLength(
    ids('Classify documents', 'tagged').length,
  );

  await page.goto('/emails');
  const rows = page.locator('tbody tr');
  await expect(rows).toHaveCount(expectedSubjects.length);
  const emails: { subject: string; status: string }[] = [];
  for (const row of await rows.all()) {
    const [subject = '', , , status = ''] = await row
      .locator('td')
      .allInnerTexts();
    emails.push({ subject: subject.trim(), status: status.trim() });
  }
  expect(
    nonEmpty(
      emails.map(({ subject }) => subject),
      '/emails rows',
    ).sort(),
  ).toEqual(expectedSubjects.sort());
  for (const { subject, status } of emails) {
    expect(['tagged', 'untagged'], subject).toContain(status);
  }

  const tagged = new Set(
    emails
      .filter(({ status }) => status === 'tagged')
      .map(({ subject }) => subject),
  );
  const attachments = nonEmpty(
    MESSAGES.filter(({ subject }) => tagged.has(subject)).flatMap(
      ({ attachments }) => (attachments ?? []).map(({ filename }) => filename),
    ),
    'attachments of the tagged emails',
  );
  await page.goto('/documents');
  await expect(page.getByRole('heading', { name: 'Documents' })).toBeVisible();
  const documents = await page
    .locator('a[href^="/documents/"]')
    .allInnerTexts();
  expect(nonEmpty(documents, '/documents links').sort()).toEqual(
    attachments.sort(),
  );
});

const expandOutput = async (step: Locator): Promise<StepOutput> => {
  const output = step.locator('details').filter({
    has: step.page().locator('summary').getByText('Output', { exact: true }),
  });
  await output.locator('summary').click();
  const json = output.locator('pre');
  await expect(json).toBeVisible();
  return JSON.parse(await json.innerText()) as StepOutput;
};
