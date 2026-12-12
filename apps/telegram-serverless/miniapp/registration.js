const webApp = window.Telegram?.WebApp;
const statusElement = document.querySelector('#status');
const signupForm = document.querySelector('#signup-form');
const verifyForm = document.querySelector('#verify-form');
const signupButton = document.querySelector('#signup-button');
const verifyButton = document.querySelector('#verify-button');
const resendButton = document.querySelector('#resend-button');
const cancelButton = document.querySelector('#cancel-button');
const registerModeButton = document.querySelector('#register-mode');
const loginModeButton = document.querySelector('#login-mode');
let pendingEmail = '';
let mode = new URLSearchParams(window.location.search).get('mode') === 'login'
  ? 'login'
  : 'register';

function showStatus(message, isError = false) {
  statusElement.textContent = message;
  statusElement.dataset.error = String(isError);
}

function callEndpoint(name, input) {
  return new Promise((resolve) => {
    if (!webApp?.Serverless?.call) {
      resolve({ status: 'unavailable' });
      return;
    }
    const requestInput = name === 'registration' && input?.action === 'verify'
      ? { ...input, init_data: webApp.initData }
      : input;
    webApp.Serverless.call(name, requestInput, (error, result) => {
      resolve(error ? { status: 'unavailable' } : result);
    });
  });
}

function setBusy(isBusy) {
  for (const button of [
    signupButton,
    verifyButton,
    resendButton,
    cancelButton,
  ]) {
    button.disabled = isBusy;
  }
}

function showVerification(email) {
  pendingEmail = email;
  signupForm.hidden = true;
  verifyForm.hidden = false;
  document.querySelector('#code').focus();
  showStatus(`If this address can ${mode === 'login' ? 'sign in' : 'register'}, check its inbox for a verification code.`);
}

function showIdentityLinked() {
  signupForm.hidden = true;
  verifyForm.hidden = true;
  showStatus('Your account is verified and linked. You can now use the financial commands in this private chat.');
}

function setMode(nextMode) {
  if (verifyForm.hidden === false) return;
  mode = nextMode;
  registerModeButton.setAttribute('aria-pressed', String(mode === 'register'));
  loginModeButton.setAttribute('aria-pressed', String(mode === 'login'));
  signupButton.textContent = mode === 'login' ? 'Send sign-in code' : 'Send registration code';
  showStatus('');
}

function showResult(result) {
  switch (result?.status) {
    case 'verification_pending':
      showVerification(
        pendingEmail ||
          document.querySelector('#email').value.trim().toLowerCase(),
      );
      break;
    case 'identity_linked_session_disabled':
    case 'authenticated':
      showIdentityLinked();
      break;
    case 'verified_profile_pending':
      showStatus('Your email is verified, but profile setup is unavailable. Try again later.', true);
      break;
    case 'session_revocation_pending':
      showStatus('Your email is verified. Telegram session cleanup could not be confirmed; use the webapp and contact support before trying Telegram again.', true);
      break;
    case 'invalid_email':
      showStatus('Enter a valid email address.', true);
      break;
    case 'invalid_code':
    case 'invalid_or_expired_code':
      showStatus(
        'That code is invalid or expired. Check your email or request a new code.',
        true,
      );
      break;
    case 'rate_limited':
      showStatus('Too many attempts. Wait a little before trying again.', true);
      break;
    case 'registration_expired':
      pendingEmail = '';
      verifyForm.hidden = true;
      signupForm.hidden = false;
      showStatus(
        'This registration expired. Start again to request a new code.',
        true,
      );
      break;
    case 'login_required':
      showStatus('This Telegram identity is already associated with a different Supabase account. Contact support.', true);
      break;
    case 'persistent_session_disabled':
      showStatus('No active Telegram session was found.', true);
      break;
    case 'logged_out':
      showStatus('You are signed out of the Telegram bot.');
      break;
    case 'session_revocation_pending':
      showStatus('Your local session was cleared, but Supabase could not confirm token revocation.', true);
      break;
    case 'registration_in_progress':
      showStatus(
        'A registration is already in progress. Continue with its email code or cancel it first.',
        true,
      );
      break;
    case 'configuration_required':
    case 'unavailable':
    case 'invalid_request':
    default:
      showStatus(
        'Authentication is temporarily unavailable. Try again later.',
        true,
      );
  }
}

signupForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  const email = document.querySelector('#email').value.trim().toLowerCase();
  if (!signupForm.reportValidity()) return;

  setBusy(true);
  const result = await callEndpoint('registration', { action: 'begin', email, mode });
  setBusy(false);
  if (result?.status === 'verification_pending') pendingEmail = email;
  showResult(result);
});

registerModeButton.addEventListener('click', () => setMode('register'));
loginModeButton.addEventListener('click', () => setMode('login'));

setMode(mode);

verifyForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  const code = document.querySelector('#code').value.trim();
  if (!/^\d{6,12}$/.test(code)) {
    showStatus('Enter the numeric verification code from your email.', true);
    return;
  }

  setBusy(true);
  const result = await callEndpoint('registration', { action: 'verify', code });
  document.querySelector('#code').value = '';
  setBusy(false);
  showResult(result);
});

resendButton.addEventListener('click', async () => {
  setBusy(true);
  const result = await callEndpoint('registration', { action: 'resend' });
  setBusy(false);
  if (result?.status === 'verification_pending') {
    showStatus(
      'If the address can be registered, a new code has been sent. Check your inbox and spam folder.',
    );
  } else {
    showResult(result);
  }
});

cancelButton.addEventListener('click', async () => {
  setBusy(true);
  const result = await callEndpoint('registration', { action: 'cancel' });
  pendingEmail = '';
  document.querySelector('#email').value = '';
  document.querySelector('#code').value = '';
  signupForm.hidden = false;
  verifyForm.hidden = true;
  setBusy(false);
  showStatus(
    result?.status === 'cancelled'
      ? 'Registration cancelled.'
      : 'Authentication is temporarily unavailable.',
    result?.status !== 'cancelled',
  );
});

webApp?.ready();
webApp?.expand();
