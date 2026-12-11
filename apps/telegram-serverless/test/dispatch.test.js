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
