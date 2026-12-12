const COMMAND_PATTERN = /^\/([a-z0-9_]+)(?:@[a-z0-9_]+)?(?:\s|$)/i;

const START_REPLY =
  'Welcome to Spud Finance Tracker. Use /register or /login for email-code access, then /income, /expense, /debt, /credit, /today, /l7, or /l30. For your privacy, do not send verification codes or financial details in chat.';
const HELP_REPLY =
  'Commands: /register, /login, /logout, /income, /expense, /debt, /credit, /today, /l7, /l30, /cancel. Use a private chat for financial operations.';
const UNKNOWN_COMMAND_REPLY =
  "I don't recognize that command. Send /start for information.";
const MESSAGE_REPLY =
  'Thanks for your message. This bot does not store messages. For your privacy, do not send verification codes or financial details in chat. Send /start for information.';

export function parseCommand(text) {
  if (typeof text !== 'string') return null;
  return COMMAND_PATTERN.exec(text)?.[1].toLowerCase() ?? null;
}

export async function dispatchMessage(message, sendMessage, options = {}) {
  const chatId = message?.chat?.id;
  if (chatId == null) return;

  const command = parseCommand(message.text);
  let response = { chat_id: chatId };

  if (command === 'register' || command === 'login') {
    if (message.chat.type !== 'private') {
      response.text =
        'For your privacy, start a private chat with this bot to register.';
    } else if (typeof options.miniAppUrl === 'string') {
      const mode = command === 'login' ? 'login' : 'register';
      const separator = options.miniAppUrl.includes('?') ? '&' : '?';
      response.text =
        'Open the secure email-code form in Telegram. Do not send verification codes in chat.';
      response.reply_markup = {
        inline_keyboard: [
          [
            {
              text: mode === 'login' ? 'Open secure login' : 'Open secure registration',
              web_app: { url: `${options.miniAppUrl}${separator}mode=${mode}` },
            },
          ],
        ],
      };
    } else {
      response.text =
        'Secure email-code authentication is not configured yet. Please try again later.';
    }
  } else if (command === 'cancel') {
    if (
      message.chat.type === 'private' &&
      Number.isSafeInteger(message.from?.id)
    ) {
      await options.cancelRegistration?.(message.from.id);
      const draftResult = await options.cancelDraft?.(message.from.id);
      response.text = draftResult === 'busy'
        ? 'A financial operation is already being processed. Wait for its result before starting another operation.'
        : 'Any pending registration or financial draft has been cancelled.';
    } else {
      response.text = 'Use /cancel in a private chat with this bot.';
    }
  } else if (command === 'logout') {
    if (message.chat.type !== 'private' || !Number.isSafeInteger(message.from?.id)) {
      response.text = 'Use /logout in a private chat with this bot.';
    } else {
      const result = await options.logout?.(message.from.id);
      await options.cancelDraft?.(message.from.id);
      response.text = result === 'logged_out'
        ? 'You are signed out of the Telegram bot.'
        : result === 'session_revocation_pending'
          ? 'Your local Telegram session was cleared, but Supabase could not confirm token revocation. Sign out from the web app and contact support.'
          : 'No Telegram session is active.';
    }
  } else if (command === 'help') {
    response.text = HELP_REPLY;
  } else if (command === 'settings') {
    response.text = 'Manage your profile, preferred currency, timezone, and accounts in the Finance Tracker web app.';
  } else if (['income', 'expense', 'debt', 'credit', 'today', 'l7', 'l30'].includes(command)) {
    if (message.chat.type !== 'private' || !Number.isSafeInteger(message.from?.id)) {
      response.text = 'For privacy, use this command in a private chat with the bot.';
    } else if (typeof options.handleFinanceCommand === 'function') {
      response.text = await options.handleFinanceCommand(
        message.from.id,
        command,
        message._updateId ?? message.message_id,
      );
    } else {
      response.text = 'Financial commands are temporarily unavailable.';
    }
  } else if (!command && message.chat.type === 'private' && Number.isSafeInteger(message.from?.id) && typeof options.handleFinanceMessage === 'function') {
    response.text = await options.handleFinanceMessage(
      message.from.id,
      message.text ?? '',
      message._updateId ?? message.message_id,
    );
    if (!response.text) response.text = MESSAGE_REPLY;
  } else {
    response.text =
      command === 'start'
        ? START_REPLY
        : command
          ? UNKNOWN_COMMAND_REPLY
          : MESSAGE_REPLY;
  }

  try {
    await sendMessage({ ...response, text: response.text });
  } catch (error) {
    console.error('Telegram message response failed', error);
    throw error;
  }
}
