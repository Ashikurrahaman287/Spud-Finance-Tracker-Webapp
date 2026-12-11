const COMMAND_PATTERN = /^\/([a-z0-9_]+)(?:@[a-z0-9_]+)?(?:\s|$)/i;

const START_REPLY =
  'Welcome to Spud Finance Tracker. This Telegram bot is being set up. Account linking and financial commands are not available yet. For your privacy, do not send passwords or financial details.';
const UNKNOWN_COMMAND_REPLY =
  "I don't recognize that command. Send /start for information.";
const MESSAGE_REPLY =
  'Thanks for your message. This bot is being set up and does not store messages. For your privacy, do not send passwords or financial details. Send /start for information.';

export function parseCommand(text) {
  if (typeof text !== 'string') return null;
  return COMMAND_PATTERN.exec(text)?.[1].toLowerCase() ?? null;
}

export async function dispatchMessage(message, sendMessage, options = {}) {
  const chatId = message?.chat?.id;
  if (chatId == null) return;

  const command = parseCommand(message.text);
  let response = { chat_id: chatId };

  if (command === 'register') {
    if (message.chat.type !== 'private') {
      response.text =
        'For your privacy, start a private chat with this bot to register.';
    } else if (typeof options.miniAppUrl === 'string') {
      response.text =
        'Open the secure registration form in Telegram. Do not send passwords or verification codes in chat.';
      response.reply_markup = {
        inline_keyboard: [
          [
            {
              text: 'Open secure registration',
              web_app: { url: options.miniAppUrl },
            },
          ],
        ],
      };
    } else {
      response.text =
        'Secure registration is not configured yet. Please try again later.';
    }
  } else if (command === 'cancel') {
    if (
      message.chat.type === 'private' &&
      Number.isSafeInteger(message.from?.id)
    ) {
      await options.cancelRegistration?.(message.from.id);
      response.text = 'Any pending registration has been cancelled.';
    } else {
      response.text = 'Use /cancel in a private chat with this bot.';
    }
  } else if (command === 'login') {
    response.text =
      'Telegram login is not available yet. Use the existing website login; Telegram login is planned for the next task.';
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
