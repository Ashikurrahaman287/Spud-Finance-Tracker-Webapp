const webApp = window.Telegram?.WebApp;
const statusElement = document.querySelector('#status');
const signupForm = document.querySelector('#signup-form');
const verifyForm = document.querySelector('#verify-form');
const signupButton = document.querySelector('#signup-button');
const verifyButton = document.querySelector('#verify-button');
const resendButton = document.querySelector('#resend-button');
const cancelButton = document.querySelector('#cancel-button');
const retryProfileButton = document.querySelector('#retry-profile-button');
let pendingEmail = '';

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
    webApp.Serverless.call(name, input, (error, result) => {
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
    retryProfileButton,
  ]) {
    button.disabled = isBusy;
  }
}

function showVerification(email) {
  pendingEmail = email;
  signupForm.hidden = true;
  verifyForm.hidden = false;
  document.querySelector('#password').value = '';
  document.querySelector('#code').focus();
  showStatus(
    `If ${email} can be registered, check its inbox for a verification code. Existing accounts must use /login.`,
  );
}

function showRegistered(profilePending = false) {
  signupForm.hidden = true;
  verifyForm.hidden = true;
  retryProfileButton.hidden = !profilePending;
  showStatus(
    profilePending
      ? 'Your email is verified. Account setup is temporarily unavailable; retry shortly.'
      : 'Your email is verified and your Telegram account is registered.',
  );
}

function showResult(result) {
  switch (result?.status) {
    case 'verification_pending':
      showVerification(
        pendingEmail ||
          document.querySelector('#email').value.trim().toLowerCase(),
      );
      break;
    case 'registered':
    case 'signed_in':
      showRegistered(false);
      break;
    case 'verified_profile_pending':
    case 'profile_setup_pending':
      showRegistered(true);
      break;
    case 'invalid_email':
      showStatus('Enter a valid email address.', true);
      break;
    case 'weak_password':
      showStatus(
        'Use at least 12 characters with upper- and lowercase letters, a number, and a symbol.',
        true,
      );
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
      showStatus(
        'This Telegram account is already associated. Use /login; Telegram login is not available yet.',
        true,
      );
      break;
    case 'already_registered':
      showRegistered(false);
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
  const password = document.querySelector('#password').value;
  if (!signupForm.reportValidity()) return;

  setBusy(true);
  const result = await callEndpoint('registration', {
    action: 'begin',
    email,
    password,
  });
  document.querySelector('#password').value = '';
  setBusy(false);
  if (result?.status === 'verification_pending') pendingEmail = email;
  showResult(result);
});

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
  document.querySelector('#password').value = '';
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

retryProfileButton.addEventListener('click', async () => {
  setBusy(true);
  const result = await callEndpoint('session', {});
  setBusy(false);
  showResult(result);
});

webApp?.ready();
webApp?.expand();
callEndpoint('session', {}).then((result) => {
  if (result?.status !== 'signed_out') showResult(result);
});
