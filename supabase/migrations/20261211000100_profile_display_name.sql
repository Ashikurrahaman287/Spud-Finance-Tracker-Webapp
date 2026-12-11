ALTER TABLE public.profiles
  ADD COLUMN display_name text
    CHECK (display_name IS NULL OR length(btrim(display_name)) BETWEEN 1 AND 80);

GRANT UPDATE (display_name) ON public.profiles TO authenticated;