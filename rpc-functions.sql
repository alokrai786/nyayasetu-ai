-- Supabase RPC Functions for NyayaSetu AI
-- Run these in Supabase SQL Editor after schema.sql

-- ===========================================
-- Credit Management RPCs
-- ===========================================

-- Atomic credit deduction
CREATE OR REPLACE FUNCTION deduct_user_credits(
  user_uuid UUID,
  amount INTEGER,
  description TEXT,
  ref_id UUID DEFAULT NULL,
  ref_type TEXT DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  current_balance INTEGER;
BEGIN
  -- Lock the row for update to prevent race conditions
  SELECT credits_balance INTO current_balance
  FROM profiles
  WHERE id = user_uuid
  FOR UPDATE;

  IF current_balance IS NULL THEN
    RAISE EXCEPTION 'User profile not found';
  END IF;

  IF current_balance < amount THEN
    RETURN FALSE;
  END IF;

  UPDATE profiles
  SET credits_balance = credits_balance - amount,
      total_credits_used = total_credits_used + amount,
      updated_at = NOW()
  WHERE id = user_uuid;

  INSERT INTO credit_transactions (user_id, type, amount, balance_after, description, reference_id, reference_type)
  VALUES (user_uuid, 'usage', -amount, current_balance - amount, description, ref_id, ref_type);

  RETURN TRUE;
END;
$$;

-- Atomic credit addition
CREATE OR REPLACE FUNCTION add_user_credits(
  user_uuid UUID,
  amount INTEGER,
  type credit_transaction_type,
  description TEXT,
  ref_id UUID DEFAULT NULL,
  ref_type TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  current_balance INTEGER;
BEGIN
  SELECT credits_balance INTO current_balance
  FROM profiles
  WHERE id = user_uuid
  FOR UPDATE;

  IF current_balance IS NULL THEN
    RAISE EXCEPTION 'User profile not found';
  END IF;

  UPDATE profiles
  SET credits_balance = credits_balance + amount,
      updated_at = NOW()
  WHERE id = user_uuid;

  IF type = 'purchase' THEN
    UPDATE profiles SET total_credits_purchased = total_credits_purchased + amount WHERE id = user_uuid;
  END IF;

  INSERT INTO credit_transactions (user_id, type, amount, balance_after, description, reference_id, reference_type)
  VALUES (user_uuid, type, amount, current_balance + amount, description, ref_id, ref_type);
END;
$$;

-- Get user credit balance
CREATE OR REPLACE FUNCTION get_user_credits(user_uuid UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  balance INTEGER;
BEGIN
  SELECT credits_balance INTO balance FROM profiles WHERE id = user_uuid;
  RETURN COALESCE(balance, 0);
END;
$$;

-- ===========================================
-- Conversation Management RPCs
-- ===========================================

-- Create conversation with initial message
CREATE OR REPLACE FUNCTION create_conversation_with_message(
  p_user_id UUID,
  p_title TEXT,
  p_language TEXT,
  p_category TEXT,
  p_initial_message TEXT,
  p_initial_role message_role DEFAULT 'user'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  conv_id UUID;
  msg_id UUID;
BEGIN
  INSERT INTO conversations (user_id, title, language, category, status)
  VALUES (p_user_id, p_title, p_language, p_category, 'active')
  RETURNING id INTO conv_id;

  INSERT INTO messages (conversation_id, user_id, role, content, type)
  VALUES (conv_id, p_user_id, p_initial_role, p_initial_message, 'text')
  RETURNING id INTO msg_id;

  UPDATE conversations SET message_count = 1, last_message_at = NOW() WHERE id = conv_id;

  RETURN conv_id;
END;
$$;

-- Add message to conversation
CREATE OR REPLACE FUNCTION add_message_to_conversation(
  p_conversation_id UUID,
  p_user_id UUID,
  p_role message_role,
  p_content TEXT,
  p_type message_type DEFAULT 'text',
  p_metadata JSONB DEFAULT '{}',
  p_token_count INTEGER DEFAULT NULL,
  p_credits_charged INTEGER DEFAULT 0,
  p_is_cached BOOLEAN DEFAULT FALSE,
  p_cache_key TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  msg_id UUID;
BEGIN
  -- Verify user owns conversation
  IF NOT EXISTS (SELECT 1 FROM conversations WHERE id = p_conversation_id AND user_id = p_user_id) THEN
    RAISE EXCEPTION 'Conversation not found or access denied';
  END IF;

  INSERT INTO messages (conversation_id, user_id, role, content, type, metadata, token_count, credits_charged, is_cached, cache_key)
  VALUES (p_conversation_id, p_user_id, p_role, p_content, p_type, p_metadata, p_token_count, p_credits_charged, p_is_cached, p_cache_key)
  RETURNING id INTO msg_id;

  RETURN msg_id;
END;
$$;

-- Update conversation metadata
CREATE OR REPLACE FUNCTION update_conversation_metadata(
  p_conversation_id UUID,
  p_user_id UUID,
  p_title TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL,
  p_jurisdiction_state TEXT DEFAULT NULL,
  p_jurisdiction_district TEXT DEFAULT NULL,
  p_incident_date DATE DEFAULT NULL,
  p_metadata JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  UPDATE conversations
  SET
    title = COALESCE(p_title, title),
    category = COALESCE(p_category, category),
    jurisdiction_state = COALESCE(p_jurisdiction_state, jurisdiction_state),
    jurisdiction_district = COALESCE(p_jurisdiction_district, jurisdiction_district),
    metadata = COALESCE(p_metadata, metadata),
    updated_at = NOW()
  WHERE id = p_conversation_id AND user_id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Conversation not found or access denied';
  END IF;
END;
$$;

-- ===========================================
-- Question Normalization & Cache Lookup
-- ===========================================

-- Normalize question for cache lookup
CREATE OR REPLACE FUNCTION normalize_question(question TEXT, language TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  RETURN md5(lower(regexp_replace(question, '\s+', ' ', 'g')) || '|' || language);
END;
$$;

-- Find approved answer with jurisdiction and fact validation
CREATE OR REPLACE FUNCTION find_approved_answer(
  p_question TEXT,
  p_language TEXT,
  p_user_facts JSONB DEFAULT '[]',
  p_jurisdiction_state TEXT DEFAULT NULL,
  p_jurisdiction_district TEXT DEFAULT NULL,
  p_category TEXT DEFAULT NULL
)
RETURNS TABLE (
  id UUID,
  question_hash TEXT,
  answer_en TEXT,
  answer_hi TEXT,
  answer_te TEXT,
  answer_bn TEXT,
  language TEXT,
  category TEXT,
  jurisdiction_state TEXT,
  jurisdiction_district TEXT,
  confidence_score DECIMAL,
  source_references UUID[],
  verification_status TEXT,
  match_type TEXT,
  similarity DECIMAL
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  q_hash TEXT;
  exact_record RECORD;
  candidate_record RECORD;
  best_similarity DECIMAL := 0;
  best_record RECORD;
BEGIN
  q_hash := normalize_question(p_question, p_language);

  -- 1. Exact hash match
  SELECT * INTO exact_record
  FROM approved_answers
  WHERE question_hash = q_hash
    AND language = p_language
    AND verification_status = 'verified'
  LIMIT 1;

  IF FOUND THEN
    IF validate_cache_match(exact_record, p_user_facts, p_jurisdiction_state, p_jurisdiction_district, p_category) THEN
      RETURN QUERY SELECT
        exact_record.id,
        exact_record.question_hash,
        exact_record.answer_en,
        exact_record.answer_hi,
        exact_record.answer_te,
        exact_record.answer_bn,
        exact_record.language,
        exact_record.category,
        exact_record.jurisdiction_state,
        exact_record.jurisdiction_district,
        exact_record.confidence_score,
        exact_record.source_references,
        exact_record.verification_status,
        'exact'::TEXT,
        1.0::DECIMAL;
    END IF;
  END IF;

  -- 2. Semantic/text similarity fallback
  FOR candidate_record IN
    SELECT *
    FROM approved_answers
    WHERE language = p_language
      AND verification_status = 'verified'
      AND question_hash != q_hash
    LIMIT 50
  LOOP
    DECLARE
      sim DECIMAL;
    BEGIN
      sim := calculate_text_similarity(p_question, candidate_record.question_en);
      IF sim > best_similarity AND sim > 0.75 THEN
        IF validate_cache_match(candidate_record, p_user_facts, p_jurisdiction_state, p_jurisdiction_district, p_category) THEN
          best_similarity := sim;
          best_record := candidate_record;
        END IF;
      END IF;
    END;
  END LOOP;

  IF best_record IS NOT NULL THEN
    RETURN QUERY SELECT
      best_record.id,
      best_record.question_hash,
      best_record.answer_en,
      best_record.answer_hi,
      best_record.answer_te,
      best_record.answer_bn,
      best_record.language,
      best_record.category,
      best_record.jurisdiction_state,
      best_record.jurisdiction_district,
      best_record.confidence_score,
      best_record.source_references,
      best_record.verification_status,
      'semantic'::TEXT,
      best_similarity;
  END IF;

  RETURN;
END;
$$;

-- Helper function for cache validation
CREATE OR REPLACE FUNCTION validate_cache_match(
  answer_record approved_answers,
  user_facts JSONB,
  jurisdiction_state TEXT,
  jurisdiction_district TEXT,
  category TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  -- Jurisdiction check
  IF answer_record.jurisdiction_state IS NOT NULL AND jurisdiction_state IS NOT NULL
     AND answer_record.jurisdiction_state != jurisdiction_state THEN
    RETURN FALSE;
  END IF;

  IF answer_record.jurisdiction_district IS NOT NULL AND jurisdiction_district IS NOT NULL
     AND answer_record.jurisdiction_district != jurisdiction_district THEN
    RETURN FALSE;
  END IF;

  -- Category check
  IF answer_record.category IS NOT NULL AND category IS NOT NULL
     AND answer_record.category != category THEN
    RETURN FALSE;
  END IF;

  -- Required facts check
  IF answer_record.required_facts IS NOT NULL AND jsonb_array_length(answer_record.required_facts) > 0 THEN
    FOR i IN 0..jsonb_array_length(answer_record.required_facts)-1 LOOP
      IF NOT (user_facts @> jsonb_build_object(answer_record.required_facts->>i, jsonb_build_object('confirmed', true))) THEN
        RETURN FALSE;
      END IF;
    END LOOP;
  END IF;

  -- Excluded facts check
  IF answer_record.excluded_facts IS NOT NULL AND jsonb_array_length(answer_record.excluded_facts) > 0 THEN
    FOR i IN 0..jsonb_array_length(answer_record.excluded_facts)-1 LOOP
      IF user_facts @> jsonb_build_object(answer_record.excluded_facts->>i, jsonb_build_object('confirmed', true)) THEN
        RETURN FALSE;
      END IF;
    END LOOP;
  END IF;

  -- Expiry check
  IF answer_record.expires_at IS NOT NULL AND answer_record.expires_at < NOW() THEN
    RETURN FALSE;
  END IF;

  RETURN TRUE;
END;
$$;

-- Text similarity function (Jaccard on word bigrams)
CREATE OR REPLACE FUNCTION calculate_text_similarity(text1 TEXT, text2 TEXT)
RETURNS DECIMAL
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  words1 TEXT[];
  words2 TEXT[];
  bigrams1 TEXT[];
  bigrams2 TEXT[];
  intersection INTEGER := 0;
  union_count INTEGER := 0;
  i INTEGER;
  j INTEGER;
  found BOOLEAN;
BEGIN
  words1 := regexp_split_to_array(lower(regexp_replace(text1, '[^\w\s]', ' ', 'g')), '\s+');
  words2 := regexp_split_to_array(lower(regexp_replace(text2, '[^\w\s]', ' ', 'g')), '\s+');

  -- Generate word bigrams
  bigrams1 := ARRAY(SELECT words1[i] || ' ' || words1[i+1] FROM generate_subscripts(words1, 1) i WHERE i < array_upper(words1, 1));
  bigrams2 := ARRAY(SELECT words2[i] || ' ' || words2[i+1] FROM generate_subscripts(words2, 1) i WHERE i < array_upper(words2, 1));

  -- Jaccard similarity
  FOR i IN 1..array_upper(bigrams1, 1) LOOP
    found := FALSE;
    FOR j IN 1..array_upper(bigrams2, 1) LOOP
      IF bigrams1[i] = bigrams2[j] THEN
        found := TRUE;
        EXIT;
      END IF;
    END LOOP;
    IF found THEN
      intersection := intersection + 1;
    END IF;
  END LOOP;

  union_count := array_length(bigrams1, 1) + array_length(bigrams2, 1) - intersection;

  IF union_count = 0 THEN
    RETURN 0;
  END IF;

  RETURN intersection::DECIMAL / union_count;
END;
$$;

-- ===========================================
-- Legal Source Retrieval
-- ===========================================

-- Retrieve relevant legal sources for a category/jurisdiction
CREATE OR REPLACE FUNCTION retrieve_legal_sources(
  p_category TEXT DEFAULT NULL,
  p_jurisdiction_state TEXT DEFAULT NULL,
  p_jurisdiction_district TEXT DEFAULT NULL,
  p_language TEXT DEFAULT 'en',
  p_limit INTEGER DEFAULT 10,
  p_incident_date DATE DEFAULT NULL
)
RETURNS TABLE (
  id UUID,
  source_type TEXT,
  title_en TEXT,
  title_hi TEXT,
  title_te TEXT,
  title_bn TEXT,
  act_name TEXT,
  act_number TEXT,
  section_number TEXT,
  section_heading TEXT,
  jurisdiction TEXT,
  state TEXT,
  full_text_en TEXT,
  full_text_hi TEXT,
  full_text_te TEXT,
  full_text_bn TEXT,
  summary_en TEXT,
  summary_hi TEXT,
  summary_te TEXT,
  summary_bn TEXT,
  official_url TEXT,
  publication_date DATE,
  effective_date DATE,
  commencement_notification TEXT,
  repealed BOOLEAN,
  superseded_by UUID,
  version INTEGER,
  tags TEXT[],
  metadata JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  SELECT
    ls.id,
    ls.source_type,
    ls.title_en,
    ls.title_hi,
    ls.title_te,
    ls.title_bn,
    ls.act_name,
    ls.act_number,
    ls.section_number,
    ls.section_heading,
    ls.jurisdiction,
    ls.state,
    ls.full_text_en,
    ls.full_text_hi,
    ls.full_text_te,
    ls.full_text_bn,
    ls.summary_en,
    ls.summary_hi,
    ls.summary_te,
    ls.summary_bn,
    ls.official_url,
    ls.publication_date,
    ls.effective_date,
    ls.commencement_notification,
    ls.repealed,
    ls.superseded_by,
    ls.version,
    ls.tags,
    ls.metadata
  FROM legal_sources ls
  WHERE ls.repealed = FALSE
    AND (p_category IS NULL OR p_category = 'general' OR ls.tags @> ARRAY[p_category])
    AND (
      p_jurisdiction_state IS NULL
      OR p_jurisdiction_state = 'India'
      OR ls.jurisdiction = 'India'
      OR ls.state = p_jurisdiction_state
    )
    AND (p_incident_date IS NULL OR ls.effective_date IS NULL OR ls.effective_date <= p_incident_date)
  ORDER BY
    CASE WHEN ls.jurisdiction = 'India' AND ls.state IS NULL THEN 0 ELSE 1 END,
    ls.effective_date DESC NULLS LAST
  LIMIT p_limit;
END;
$$;

-- ===========================================
-- Private User Memory
-- ===========================================

CREATE OR REPLACE FUNCTION save_private_memory(
  p_user_id UUID,
  p_conversation_id UUID DEFAULT NULL,
  p_key TEXT,
  p_value JSONB,
  p_category TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  INSERT INTO private_user_memory (user_id, conversation_id, key, value, category)
  VALUES (p_user_id, p_conversation_id, p_key, p_value, p_category)
  ON CONFLICT (user_id, key) DO UPDATE SET
    value = EXCLUDED.value,
    category = EXCLUDED.category,
    conversation_id = EXCLUDED.conversation_id,
    updated_at = NOW();
END;
$$;

CREATE OR REPLACE FUNCTION get_private_memory(
  p_user_id UUID,
  p_conversation_id UUID DEFAULT NULL
)
RETURNS TABLE (
  id UUID,
  key TEXT,
  value JSONB,
  category TEXT,
  created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  SELECT pum.id, pum.key, pum.value, pum.category, pum.created_at
  FROM private_user_memory pum
  WHERE pum.user_id = p_user_id
    AND (p_conversation_id IS NULL OR pum.conversation_id = p_conversation_id)
  ORDER BY pum.created_at DESC;
END;
$$;

-- ===========================================
-- AI Usage Logging
-- ===========================================

CREATE OR REPLACE FUNCTION log_ai_usage(
  p_user_id UUID DEFAULT NULL,
  p_conversation_id UUID DEFAULT NULL,
  p_message_id UUID DEFAULT NULL,
  p_provider TEXT,
  p_model TEXT,
  p_operation TEXT,
  p_prompt_tokens INTEGER,
  p_completion_tokens INTEGER,
  p_estimated_cost_usd DECIMAL,
  p_latency_ms INTEGER DEFAULT NULL,
  p_status TEXT,
  p_error_message TEXT DEFAULT NULL,
  p_cache_hit BOOLEAN DEFAULT FALSE,
  p_cache_key TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT '{}'
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  INSERT INTO ai_usage_logs (
    user_id, conversation_id, message_id, provider, model, operation,
    prompt_tokens, completion_tokens, total_tokens, estimated_cost_usd,
    latency_ms, status, error_message, cache_hit, cache_key, metadata
  ) VALUES (
    p_user_id, p_conversation_id, p_message_id, p_provider, p_model, p_operation,
    p_prompt_tokens, p_completion_tokens, p_prompt_tokens + p_completion_tokens, p_estimated_cost_usd,
    p_latency_ms, p_status, p_error_message, p_cache_hit, p_cache_key, p_metadata
  );
END;
$$;

-- ===========================================
-- Cache Invalidation on Legal Updates
-- ===========================================

CREATE OR REPLACE FUNCTION invalidate_affected_answers(p_source_ids UUID[])
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  affected_count INTEGER;
BEGIN
  UPDATE approved_answers
  SET verification_status = 'superseded',
      updated_at = NOW()
  WHERE source_references && p_source_ids
    AND verification_status NOT IN ('superseded', 'rejected')
    AND verification_status IS NOT NULL;

  GET DIAGNOSTICS affected_count = ROW_COUNT;
  RETURN affected_count;
END;
$$;

-- ===========================================
-- Payment & Credit Granting
-- ===========================================

CREATE OR REPLACE FUNCTION grant_credits_on_payment(
  p_user_id UUID,
  p_payment_id UUID,
  p_credits INTEGER,
  p_amount_paise INTEGER
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  -- Add credits
  PERFORM add_user_credits(p_user_id, p_credits, 'purchase', 'Purchased ' || p_credits || ' AI credits', p_payment_id, 'payment');

  -- Update payment status
  UPDATE payments
  SET status = 'completed',
      completed_at = NOW(),
      provider_payment_id = COALESCE(provider_payment_id, 'manual_' || gen_random_uuid())
  WHERE id = p_payment_id AND user_id = p_user_id;

  -- Log audit
  INSERT INTO admin_audit_logs (admin_id, action, target_type, target_id, new_values, reason)
  VALUES (p_user_id, 'approve', 'payment', p_payment_id,
    jsonb_build_object('status', 'completed', 'credits_granted', p_credits),
    'Payment verified, credits granted');
END;
$$;

-- ===========================================
-- Conversation Summary & Fact Confirmation
-- ===========================================

CREATE OR REPLACE FUNCTION update_conversation_fact_summary(
  p_conversation_id UUID,
  p_user_id UUID,
  p_fact_summary TEXT,
  p_fact_confirmed BOOLEAN,
  p_current_step TEXT,
  p_missing_fields TEXT[] DEFAULT '{}'
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  UPDATE conversations
  SET
    metadata = jsonb_set(
      COALESCE(metadata, '{}'),
      '{factSummary}',
      to_jsonb(p_fact_summary)
    ),
    metadata = jsonb_set(
      metadata,
      '{factConfirmed}',
      to_jsonb(p_fact_confirmed)
    ),
    metadata = jsonb_set(
      metadata,
      '{currentStep}',
      to_jsonb(p_current_step)
    ),
    metadata = jsonb_set(
      metadata,
      '{missingFields}',
      to_jsonb(p_missing_fields)
    ),
    updated_at = NOW()
  WHERE id = p_conversation_id AND user_id = p_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Conversation not found or access denied';
  END IF;
END;
$$;

-- ===========================================
-- Statistics & Analytics
-- ===========================================

CREATE OR REPLACE FUNCTION get_user_stats(p_user_id UUID)
RETURNS TABLE (
  total_conversations INTEGER,
  total_messages INTEGER,
  total_applications INTEGER,
  total_documents INTEGER,
  credits_balance INTEGER,
  credits_used INTEGER,
  credits_purchased INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  SELECT
    (SELECT COUNT(*) FROM conversations WHERE user_id = p_user_id) AS total_conversations,
    (SELECT COUNT(*) FROM messages WHERE user_id = p_user_id) AS total_messages,
    (SELECT COUNT(*) FROM generated_applications WHERE user_id = p_user_id) AS total_applications,
    (SELECT COUNT(*) FROM user_documents WHERE user_id = p_user_id) AS total_documents,
    (SELECT credits_balance FROM profiles WHERE id = p_user_id) AS credits_balance,
    (SELECT total_credits_used FROM profiles WHERE id = p_user_id) AS credits_used,
    (SELECT total_credits_purchased FROM profiles WHERE id = p_user_id) AS credits_purchased;
END;
$$;

CREATE OR REPLACE FUNCTION get_platform_stats()
RETURNS TABLE (
  total_users INTEGER,
  active_users_30d INTEGER,
  total_conversations INTEGER,
  total_applications INTEGER,
  total_revenue_paise BIGINT,
  total_credits_used BIGINT,
  cache_hit_rate DECIMAL,
  avg_response_time_ms INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  SELECT
    (SELECT COUNT(*) FROM profiles WHERE status = 'active') AS total_users,
    (SELECT COUNT(*) FROM profiles WHERE status = 'active' AND last_active_at > NOW() - INTERVAL '30 days') AS active_users_30d,
    (SELECT COUNT(*) FROM conversations) AS total_conversations,
    (SELECT COUNT(*) FROM generated_applications) AS total_applications,
    (SELECT COALESCE(SUM(amount_paise), 0) FROM payments WHERE status = 'completed') AS total_revenue_paise,
    (SELECT COALESCE(SUM(total_credits_used), 0) FROM profiles) AS total_credits_used,
    (SELECT CASE WHEN total > 0 THEN ROUND(hits::DECIMAL / total * 100, 1) ELSE 0 END
     FROM (
       SELECT COUNT(*) as total FROM ai_usage_logs
     ) t1, (
       SELECT COUNT(*) as hits FROM ai_usage_logs WHERE cache_hit = TRUE
     ) t2) AS cache_hit_rate,
    (SELECT ROUND(AVG(latency_ms)) FROM ai_usage_logs WHERE latency_ms IS NOT NULL) AS avg_response_time_ms;
END;
$$;

-- ===========================================
-- Grant Execute Permissions
-- ===========================================

GRANT EXECUTE ON FUNCTION deduct_user_credits(UUID, INTEGER, TEXT, UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION add_user_credits(UUID, INTEGER, credit_transaction_type, TEXT, UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION get_user_credits(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION create_conversation_with_message(UUID, TEXT, TEXT, TEXT, TEXT, message_role) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION add_message_to_conversation(UUID, UUID, message_role, TEXT, message_type, JSONB, INTEGER, INTEGER, BOOLEAN, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION update_conversation_metadata(UUID, UUID, TEXT, TEXT, TEXT, TEXT, DATE, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION normalize_question(TEXT, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION find_approved_answer(TEXT, TEXT, JSONB, TEXT, TEXT, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION retrieve_legal_sources(TEXT, TEXT, TEXT, TEXT, INTEGER, DATE) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION save_private_memory(UUID, UUID, TEXT, JSONB, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION get_private_memory(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION log_ai_usage(UUID, UUID, UUID, TEXT, TEXT, TEXT, INTEGER, INTEGER, DECIMAL, INTEGER, TEXT, TEXT, BOOLEAN, TEXT, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION invalidate_affected_answers(UUID[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION grant_credits_on_payment(UUID, UUID, INTEGER, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION update_conversation_fact_summary(UUID, UUID, TEXT, BOOLEAN, TEXT, TEXT[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION get_user_stats(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION get_platform_stats() TO authenticated, service_role;