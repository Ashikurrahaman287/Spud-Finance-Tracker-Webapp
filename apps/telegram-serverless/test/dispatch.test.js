import assert from 'node:assert/strict';
import test from 'node:test';

import { dispatchMessage, parseCommand } from '../tgcloud/lib/dispatch.js';

test('parseCommand normalizes commands and ignores non-command messages', () => {
  assert.equal(parseCommand('/START'), 'start');
  assert.equal(parseCommand('/help@finance_bot details'), 'help');
  assert.equal(parseCommand('hello'), null);
  assert.equal(parseCommand(undefined), null);
});

test('/start sends the welcome message to the incoming chat', async () => {
  const sent = [];

  await dispatchMessage({ chat: { id: 42 }, text: '/start' }, async (message) =>
    sent.push(message),
  );

  assert.equal(sent.length, 1);
  assert.equal(sent[0].chat_id, 42);
  assert.match(sent[0].text, /^Welcome to Spud Finance Tracker\./);
  assert.match(sent[0].text, /do not send verification codes or financial details/);
});

test('unknown commands receive a helpful response', async () => {
  let reply;

  await dispatchMessage(
    { chat: { id: 7 }, text: '/not_a_command' },
    async (message) => {
      reply = message.text;
    },
  );

  assert.match(reply, /don't recognize that command/i);
});

test('/register and /login open the secure Mini App in the selected mode', async () => {
  for (const [command, mode, label] of [
    ['/register', 'register', 'Open secure registration'],
    ['/login', 'login', 'Open secure login'],
  ]) {
    let reply;
    await dispatchMessage(
      { chat: { id: 8, type: 'private' }, text: command, from: { id: 8 } },
      async (message) => { reply = message; },
      { miniAppUrl: 'https://app123.tgcloud.ai/' },
    );
    assert.match(reply.text, /Do not send verification codes in chat/);
    assert.deepEqual(reply.reply_markup.inline_keyboard[0][0], {
      text: label,
      web_app: { url: `https://app123.tgcloud.ai/?mode=${mode}` },
    });
  }
});

test('finance commands and normal messages are delegated with verified Telegram identity and update ID', async () => {
  const calls = [];
  await dispatchMessage(
    { chat: { id: 7, type: 'private' }, from: { id: 7 }, text: '/income', _updateId: 99 },
    async () => {},
    {
      handleFinanceCommand: async (...args) => { calls.push(['command', ...args]); return 'Income flow started.'; },
      handleFinanceMessage: async (...args) => { calls.push(['message', ...args]); return 'Next step.'; },
    },
  );
  await dispatchMessage(
    { chat: { id: 7, type: 'private' }, from: { id: 7 }, text: '10.25', _updateId: 100 },
    async () => {},
    { handleFinanceMessage: async (...args) => { calls.push(['message', ...args]); return 'Select category.'; } },
  );
  assert.deepEqual(calls, [
    ['command', 7, 'income', 99],
    ['message', 7, '10.25', 100],
  ]);
});

test('/logout revokes the session through the supplied auth service', async () => {
  let userId;
  let clearedDraft;
  let reply;
  await dispatchMessage(
    { chat: { id: 22, type: 'private' }, from: { id: 22 }, text: '/logout' },
    async (message) => { reply = message.text; },
    {
      logout: async (id) => { userId = id; return 'logged_out'; },
      cancelDraft: async (id) => { clearedDraft = id; return 'cancelled'; },
    },
  );
  assert.equal(userId, 22);
  assert.equal(clearedDraft, 22);
  assert.match(reply, /signed out/i);
});

test('/cancel does not claim a financial operation was cancelled while it is being processed', async () => {
  let reply;
  await dispatchMessage(
    { chat: { id: 33, type: 'private' }, from: { id: 33 }, text: '/cancel' },
    async (message) => { reply = message.text; },
    {
      cancelRegistration: async () => {},
      cancelDraft: async () => 'busy',
    },
  );
  assert.match(reply, /already being processed/i);
});

test('ordinary messages are acknowledged without echoing or persisting content', async () => {
  let reply;
  const privateText = 'my bank password is private';

  await dispatchMessage(
    { chat: { id: 9 }, text: privateText },
    async (message) => {
      reply = message.text;
    },
  );

  assert.doesNotMatch(reply, /bank password/i);
  assert.match(reply, /does not store messages/);
});

test('messages without a chat are ignored', async () => {
  let sent = false;

  await dispatchMessage({ text: '/start' }, async () => {
    sent = true;
  });

  assert.equal(sent, false);
});

test('send failures are logged and rethrown', async () => {
  const originalError = console.error;
  const failure = new Error('send failed');
  let wasLogged = false;
  console.error = () => {
    wasLogged = true;
  };

  try {
    await assert.rejects(
      dispatchMessage({ chat: { id: 3 }, text: '/start' }, async () => {
        throw failure;
      }),
      failure,
    );
  } finally {
    console.error = originalError;
  }

  assert.equal(wasLogged, true);
});
