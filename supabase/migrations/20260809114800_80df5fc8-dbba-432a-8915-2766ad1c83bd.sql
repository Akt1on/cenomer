-- Приватные функции: убираем доступ у неавторизованных
REVOKE ALL ON FUNCTION public.activate_referral(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.activate_referral(TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_price_historical_min(UUID, NUMERIC, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_price_historical_min(UUID, NUMERIC, INT) TO service_role;

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

-- Публичные read-only функции — доступ явно ограничен ролями API
REVOKE ALL ON FUNCTION public.get_store_rating(INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_store_rating(INT) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_weekly_deals(INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_weekly_deals(INT) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_top_searches(INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_top_searches(INT) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_product_best_price(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_product_best_price(UUID) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.increment_search_stat(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.increment_search_stat(TEXT) TO anon, authenticated, service_role;