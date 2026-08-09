-- ══════════════════════════════════════════════════════════════
-- 1. products.best_price (денормализация для быстрых выборок)
-- ══════════════════════════════════════════════════════════════
ALTER TABLE public.products ADD COLUMN IF NOT EXISTS best_price NUMERIC(10,2);
CREATE INDEX IF NOT EXISTS products_best_price_idx ON public.products(best_price);
CREATE INDEX IF NOT EXISTS price_history_recorded_at_idx ON public.price_history (recorded_at DESC);
CREATE INDEX IF NOT EXISTS store_products_is_promo_idx ON public.store_products (is_promo) WHERE is_promo = true;

-- ══════════════════════════════════════════════════════════════
-- 2. device_tokens
-- ══════════════════════════════════════════════════════════════
CREATE TABLE public.device_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  token TEXT NOT NULL,
  platform TEXT NOT NULL DEFAULT 'unknown',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, token)
);
CREATE INDEX device_tokens_user_idx ON public.device_tokens(user_id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.device_tokens TO authenticated;
GRANT ALL ON public.device_tokens TO service_role;
ALTER TABLE public.device_tokens ENABLE ROW LEVEL SECURITY;
CREATE POLICY "device_tokens self all" ON public.device_tokens
  FOR ALL TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

-- ══════════════════════════════════════════════════════════════
-- 3. referrals / referral_rewards / subscriptions
-- ══════════════════════════════════════════════════════════════
CREATE TABLE public.referrals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  code TEXT NOT NULL UNIQUE,
  invited_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX referrals_code_idx ON public.referrals(code);

CREATE TABLE public.referral_rewards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reward_type TEXT NOT NULL DEFAULT 'premium_month',
  granted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ,
  UNIQUE (referrer_id, referred_id)
);
CREATE INDEX referral_rewards_referrer_idx ON public.referral_rewards(referrer_id);

CREATE TABLE public.subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  plan TEXT NOT NULL DEFAULT 'free',
  source TEXT NOT NULL DEFAULT 'manual',
  starts_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX subscriptions_expires_idx ON public.subscriptions(expires_at);

GRANT SELECT, INSERT ON public.referrals TO authenticated;
GRANT SELECT ON public.referral_rewards TO authenticated;
GRANT SELECT ON public.subscriptions TO authenticated;
GRANT ALL ON public.referrals, public.referral_rewards, public.subscriptions TO service_role;

ALTER TABLE public.referrals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.referral_rewards ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "referrals self read" ON public.referrals FOR SELECT TO authenticated USING (auth.uid() = user_id);
CREATE POLICY "referrals self insert" ON public.referrals FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
CREATE POLICY "referral_rewards self read" ON public.referral_rewards FOR SELECT TO authenticated USING (auth.uid() = referrer_id);
CREATE POLICY "subscriptions self read" ON public.subscriptions FOR SELECT TO authenticated USING (auth.uid() = user_id);

-- ══════════════════════════════════════════════════════════════
-- 4. Автосоздание реферального кода + free-подписки
--    (расширяем существующий handle_new_user, без новых auth-триггеров)
-- ══════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  new_code TEXT;
  attempts INT := 0;
BEGIN
  INSERT INTO public.profiles (id, display_name, avatar_url)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'name', NEW.raw_user_meta_data->>'full_name', split_part(NEW.email,'@',1)),
    NEW.raw_user_meta_data->>'avatar_url'
  )
  ON CONFLICT (id) DO NOTHING;

  LOOP
    new_code := upper(substring(md5(random()::text || NEW.id::text) FROM 1 FOR 6));
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.referrals WHERE code = new_code);
    attempts := attempts + 1;
    EXIT WHEN attempts > 10;
  END LOOP;

  INSERT INTO public.referrals (user_id, code) VALUES (NEW.id, new_code)
  ON CONFLICT (user_id) DO NOTHING;

  INSERT INTO public.subscriptions (user_id, plan) VALUES (NEW.id, 'free')
  ON CONFLICT (user_id) DO NOTHING;

  RETURN NEW;
END;
$$;

-- Бэкфилл для уже существующих пользователей
INSERT INTO public.referrals (user_id, code)
SELECT u.id, upper(substring(md5(random()::text || u.id::text) FROM 1 FOR 6))
FROM auth.users u
ON CONFLICT (user_id) DO NOTHING;

INSERT INTO public.subscriptions (user_id, plan)
SELECT u.id, 'free' FROM auth.users u
ON CONFLICT (user_id) DO NOTHING;

-- ══════════════════════════════════════════════════════════════
-- 5. Активация реферального кода
-- ══════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.activate_referral(referral_code TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_referrer UUID;
  v_user UUID := auth.uid();
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('error', 'Требуется авторизация');
  END IF;

  SELECT user_id INTO v_referrer FROM public.referrals WHERE code = upper(trim(referral_code));

  IF v_referrer IS NULL THEN
    RETURN jsonb_build_object('error', 'Код не найден');
  END IF;
  IF v_referrer = v_user THEN
    RETURN jsonb_build_object('error', 'Нельзя использовать свой код');
  END IF;
  IF EXISTS (SELECT 1 FROM public.referrals WHERE user_id = v_user AND invited_by IS NOT NULL) THEN
    RETURN jsonb_build_object('error', 'Реферальный код уже был активирован');
  END IF;

  UPDATE public.referrals SET invited_by = v_referrer WHERE user_id = v_user;

  INSERT INTO public.referral_rewards (referrer_id, referred_id, reward_type, expires_at)
  VALUES (v_referrer, v_user, 'premium_month', now() + interval '30 days')
  ON CONFLICT (referrer_id, referred_id) DO NOTHING;

  INSERT INTO public.subscriptions (user_id, plan, source, expires_at)
  VALUES (v_referrer, 'premium', 'referral', now() + interval '30 days')
  ON CONFLICT (user_id) DO UPDATE
    SET plan = 'premium',
        source = 'referral',
        expires_at = GREATEST(COALESCE(public.subscriptions.expires_at, now()), now()) + interval '30 days';

  RETURN jsonb_build_object('success', true);
END;
$$;

-- ══════════════════════════════════════════════════════════════
-- 6. search_stats
-- ══════════════════════════════════════════════════════════════
CREATE TABLE public.search_stats (
  query      TEXT PRIMARY KEY,
  count      INT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX search_stats_count_idx ON public.search_stats (count DESC);
GRANT SELECT ON public.search_stats TO anon, authenticated;
GRANT ALL ON public.search_stats TO service_role;
ALTER TABLE public.search_stats ENABLE ROW LEVEL SECURITY;
CREATE POLICY "search_stats read all" ON public.search_stats FOR SELECT USING (true);

CREATE OR REPLACE FUNCTION public.increment_search_stat(search_query TEXT)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  INSERT INTO public.search_stats (query, count, updated_at)
  VALUES (lower(trim(search_query)), 1, now())
  ON CONFLICT (query) DO UPDATE
    SET count = public.search_stats.count + 1, updated_at = now();
$$;

CREATE OR REPLACE FUNCTION public.get_top_searches(lim INT DEFAULT 8)
RETURNS TABLE (query TEXT, count INT)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT s.query, s.count FROM public.search_stats s
  WHERE s.updated_at > now() - interval '30 days'
  ORDER BY s.count DESC LIMIT lim;
$$;

-- ══════════════════════════════════════════════════════════════
-- 7. Аналитические RPC
-- ══════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.get_store_rating(days INT DEFAULT 30)
RETURNS TABLE (store_id UUID, category_id UUID, avg_price NUMERIC, cnt BIGINT)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT ph.store_id, p.category_id,
         ROUND(AVG(ph.price)::numeric, 2) AS avg_price,
         COUNT(*) AS cnt
  FROM public.price_history ph
  JOIN public.products p ON p.id = ph.product_id
  WHERE ph.recorded_at >= now() - (days || ' days')::interval
  GROUP BY ph.store_id, p.category_id;
$$;

CREATE OR REPLACE FUNCTION public.get_weekly_deals(lim INT DEFAULT 8)
RETURNS TABLE (id UUID, slug TEXT, name TEXT, image_url TEXT, best_price NUMERIC, max_price NUMERIC)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT p.id, p.slug, p.name, p.image_url,
         MIN(sp.price) AS best_price,
         MAX(sp.old_price) AS max_price
  FROM public.products p
  JOIN public.store_products sp
    ON sp.product_id = p.id AND sp.is_promo = true AND sp.in_stock = true
  GROUP BY p.id, p.slug, p.name, p.image_url
  ORDER BY MIN(sp.price) ASC
  LIMIT lim;
$$;

CREATE OR REPLACE FUNCTION public.is_price_historical_min(
  p_product_id UUID, p_current_price NUMERIC, p_days INT DEFAULT 30
)
RETURNS BOOLEAN
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT p_current_price <= COALESCE(
    (SELECT MIN(price) FROM public.price_history
     WHERE product_id = p_product_id
       AND recorded_at >= now() - (p_days || ' days')::interval),
    p_current_price);
$$;

CREATE OR REPLACE FUNCTION public.get_product_best_price(p_product_id UUID)
RETURNS NUMERIC
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT MIN(price) FROM public.store_products
  WHERE product_id = p_product_id AND in_stock = true;
$$;

-- ══════════════════════════════════════════════════════════════
-- 8. Первичный расчёт best_price + автозадачи
-- ══════════════════════════════════════════════════════════════
UPDATE public.products p
SET best_price = (SELECT MIN(sp.price) FROM public.store_products sp
                  WHERE sp.product_id = p.id AND sp.in_stock = true);

CREATE EXTENSION IF NOT EXISTS pg_cron;

SELECT cron.unschedule('cleanup-price-history') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cleanup-price-history');
SELECT cron.unschedule('update-best-prices')    WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'update-best-prices');
SELECT cron.unschedule('expire-subscriptions')  WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'expire-subscriptions');

SELECT cron.schedule('cleanup-price-history', '0 3 * * *', $$
  DELETE FROM public.price_history WHERE recorded_at < now() - interval '90 days';
$$);

SELECT cron.schedule('update-best-prices', '15 */6 * * *', $$
  UPDATE public.products p
  SET best_price = (SELECT MIN(sp.price) FROM public.store_products sp
                    WHERE sp.product_id = p.id AND sp.in_stock = true);
$$);

SELECT cron.schedule('expire-subscriptions', '0 1 * * *', $$
  UPDATE public.subscriptions
  SET plan = 'free', source = 'manual', expires_at = NULL
  WHERE expires_at IS NOT NULL AND expires_at < now() AND plan <> 'free';
$$);