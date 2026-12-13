CREATE UNIQUE INDEX telegram_accounts_one_active_user_idx
  ON public.telegram_accounts (user_id)
  WHERE status = 'active';
