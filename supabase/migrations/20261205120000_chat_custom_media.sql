-- Team-wide custom GIF and sticker library for chat

CREATE TABLE IF NOT EXISTS public.chat_custom_media (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind text NOT NULL CHECK (kind IN ('gif', 'sticker')),
  name text NOT NULL DEFAULT '',
  url text NOT NULL,
  thumb_url text,
  file_type text,
  created_by uuid,
  created_by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS chat_custom_media_kind_created_at_idx
  ON public.chat_custom_media (kind, created_at DESC);

ALTER TABLE public.chat_custom_media ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated agents can manage chat_custom_media" ON public.chat_custom_media;
CREATE POLICY "Authenticated agents can manage chat_custom_media"
ON public.chat_custom_media FOR ALL TO authenticated
USING ((auth.jwt() ->> 'email'::text) = 'agents@tallycare.local'::text)
WITH CHECK ((auth.jwt() ->> 'email'::text) = 'agents@tallycare.local'::text);

DROP POLICY IF EXISTS "Public read chat_custom_media" ON public.chat_custom_media;
CREATE POLICY "Public read chat_custom_media"
ON public.chat_custom_media FOR SELECT TO anon, authenticated
USING (true);
