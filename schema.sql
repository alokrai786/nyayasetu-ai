-- NyayaSetu AI Database Schema
-- PostgreSQL + Supabase (with pgvector for embeddings)
-- Run this in Supabase SQL Editor or via migrations

-- ===========================================
-- Extensions
-- ===========================================
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "pgvector";
CREATE EXTENSION IF NOT EXISTS "pg_trgm";

-- ===========================================
-- Enums
-- ===========================================
CREATE TYPE user_role AS ENUM ('user', 'lawyer', 'admin', 'super_admin');
CREATE TYPE user_status AS ENUM ('active', 'suspended', 'deleted', 'pending_verification');
CREATE TYPE subscription_tier AS ENUM ('free', 'citizen_basic', 'citizen_pro', 'lawyer_entry', 'lawyer_pro', 'lawyer_advanced', 'business', 'institutional');
CREATE TYPE credit_transaction_type AS ENUM ('purchase', 'usage', 'refund', 'bonus', 'admin_adjustment', 'expired');
CREATE TYPE payment_status AS ENUM ('pending', 'completed', 'failed', 'refunded', 'cancelled');
CREATE TYPE payment_provider AS ENUM ('razorpay', 'stripe', 'manual');
CREATE TYPE conversation_status AS ENUM ('active', 'archived', 'deleted');
CREATE TYPE message_role AS ENUM ('user', 'assistant', 'system', 'tool');
CREATE TYPE message_type AS ENUM ('text', 'structured', 'draft_generation', 'document_analysis', 'authority_lookup', 'error');
CREATE TYPE application_category_type AS ENUM (
  'land_property', 'police_safety', 'cybercrime', 'banking_finance',
  'consumer', 'electricity_utility', 'money_recovery', 'government_service',
  'custom'
);
CREATE TYPE application_template_status AS ENUM ('draft', 'published', 'archived', 'deprecated');
CREATE TYPE generated_application_status AS ENUM ('draft', 'finalized', 'downloaded', 'submitted', 'archived');
CREATE TYPE legal_source_type AS ENUM ('act', 'rule', 'regulation', 'notification', 'circular', 'judgment', 'order', 'amendment', 'procedure', 'faq');
CREATE TYPE legal_verification_status AS ENUM ('pending', 'verified', 'rejected', 'superseded', 'expired');
CREATE TYPE legal_update_status AS ENUM ('detected', 'downloaded', 'extracted', 'change_identified', 'pending_verification', 'approved', 'published', 'rejected', 'superseded');
CREATE TYPE authority_type AS ENUM ('police', 'cybercrime', 'revenue', 'consumer', 'banking', 'electricity', 'rti', 'legal_aid', 'court', 'tribunal', 'government_dept', 'other');
CREATE TYPE document_type AS ENUM ('bank_letter', 'account_freeze_notice', 'fir_copy', 'police_notice', 'legal_notice', 'consumer_invoice', 'property_record', 'agreement', 'government_letter', 'electricity_bill', 'court_order', 'other');
CREATE TYPE document_analysis_status AS ENUM ('pending', 'processing', 'completed', 'failed');
CREATE TYPE admin_action_type AS ENUM ('create', 'update', 'delete', 'approve', 'reject', 'publish', 'archive', 'verify', 'impersonate', 'export', 'config_change');

-- ===========================================
-- Core Tables
-- ===========================================

-- Profiles (extends Supabase auth.users)
CREATE TABLE profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role user_role NOT NULL DEFAULT 'user',
  status user_status NOT NULL DEFAULT 'pending_verification',
  full_name TEXT,
  phone TEXT,
  phone_verified_at TIMESTAMPTZ,
  language TEXT NOT NULL DEFAULT 'en' CHECK (language IN ('en', 'hi', 'te', 'bn')),
  theme TEXT NOT NULL DEFAULT 'system' CHECK (theme IN ('light', 'dark', 'system')),
  subscription_tier subscription_tier NOT NULL DEFAULT 'free',
  subscription_expires_at TIMESTAMPTZ,
  credits_balance INTEGER NOT NULL DEFAULT 5, -- 5 free credits on signup
  total_credits_purchased INTEGER NOT NULL DEFAULT 0,
  total_credits_used INTEGER NOT NULL DEFAULT 0,
  referral_code TEXT UNIQUE,
  referred_by UUID REFERENCES profiles(id),
  email_notifications BOOLEAN NOT NULL DEFAULT TRUE,
  push_notifications BOOLEAN NOT NULL DEFAULT TRUE,
  marketing_consent BOOLEAN NOT NULL DEFAULT FALSE,
  last_active_at TIMESTAMPTZ DEFAULT NOW(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX idx_profiles_role ON profiles(role);
CREATE INDEX idx_profiles_status ON profiles(status);
CREATE INDEX idx_profiles_language ON profiles(language);
CREATE INDEX idx_profiles_referral_code ON profiles(referral_code);
CREATE INDEX idx_profiles_referred_by ON profiles(referred_by);

-- Trigger to auto-update updated_at
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ language 'plpgsql';

CREATE TRIGGER update_profiles_updated_at
  BEFORE UPDATE ON profiles
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Credit System
-- ===========================================

CREATE TABLE credit_transactions (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  type credit_transaction_type NOT NULL,
  amount INTEGER NOT NULL, -- positive for credit, negative for debit
  balance_after INTEGER NOT NULL,
  description TEXT NOT NULL,
  reference_id UUID, -- payment_id, conversation_id, etc.
  reference_type TEXT, -- 'payment', 'conversation', 'admin', etc.
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_credit_transactions_user_id ON credit_transactions(user_id);
CREATE INDEX idx_credit_transactions_type ON credit_transactions(type);
CREATE INDEX idx_credit_transactions_created_at ON credit_transactions(created_at DESC);
CREATE INDEX idx_credit_transactions_reference ON credit_transactions(reference_id, reference_type);

-- Payments
CREATE TABLE payments (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  provider payment_provider NOT NULL DEFAULT 'razorpay',
  provider_order_id TEXT NOT NULL,
  provider_payment_id TEXT,
  provider_signature TEXT,
  amount_paise INTEGER NOT NULL, -- Amount in paise (INR)
  currency TEXT NOT NULL DEFAULT 'INR',
  credits_granted INTEGER NOT NULL,
  status payment_status NOT NULL DEFAULT 'pending',
  description TEXT,
  metadata JSONB DEFAULT '{}',
  webhook_received_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  failed_at TIMESTAMPTZ,
  failure_reason TEXT,
  refunded_at TIMESTAMPTZ,
  refund_reason TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX idx_payments_provider_order_id ON payments(provider_order_id) WHERE provider_order_id IS NOT NULL;
CREATE INDEX idx_payments_user_id ON payments(user_id);
CREATE INDEX idx_payments_status ON payments(status);
CREATE INDEX idx_payments_created_at ON payments(created_at DESC);

CREATE TRIGGER update_payments_updated_at
  BEFORE UPDATE ON payments
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Conversations & Messages
-- ===========================================

CREATE TABLE conversations (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  title TEXT,
  status conversation_status NOT NULL DEFAULT 'active',
  language TEXT NOT NULL DEFAULT 'en' CHECK (language IN ('en', 'hi', 'te', 'bn')),
  category TEXT,
  jurisdiction_state TEXT,
  jurisdiction_district TEXT,
  metadata JSONB DEFAULT '{}',
  message_count INTEGER NOT NULL DEFAULT 0,
  credits_used INTEGER NOT NULL DEFAULT 0,
  last_message_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX idx_conversations_user_id ON conversations(user_id);
CREATE INDEX idx_conversations_status ON conversations(status);
CREATE INDEX idx_conversations_last_message_at ON conversations(last_message_at DESC);
CREATE INDEX idx_conversations_category ON conversations(category);

CREATE TRIGGER update_conversations_updated_at
  BEFORE UPDATE ON conversations
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TABLE messages (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  conversation_id UUID NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  role message_role NOT NULL,
  type message_type NOT NULL DEFAULT 'text',
  content TEXT NOT NULL,
  metadata JSONB DEFAULT '{}', -- citations, sources, structured data, etc.
  token_count INTEGER,
  credits_charged INTEGER NOT NULL DEFAULT 0,
  is_cached BOOLEAN NOT NULL DEFAULT FALSE,
  cache_key TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_messages_conversation_id ON messages(conversation_id);
CREATE INDEX idx_messages_user_id ON messages(user_id);
CREATE INDEX idx_messages_created_at ON messages(created_at);
CREATE INDEX idx_messages_cache_key ON messages(cache_key) WHERE cache_key IS NOT NULL;

-- ===========================================
-- Private User Memory (Layer 3)
-- ===========================================

CREATE TABLE private_user_memory (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  conversation_id UUID REFERENCES conversations(id) ON DELETE SET NULL,
  key TEXT NOT NULL,
  value JSONB NOT NULL,
  category TEXT, -- 'fact', 'preference', 'document', 'draft', 'correction'
  tags TEXT[] DEFAULT '{}',
  expires_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (user_id, key)
);

CREATE INDEX idx_private_user_memory_user_id ON private_user_memory(user_id);
CREATE INDEX idx_private_user_memory_conversation_id ON private_user_memory(conversation_id);
CREATE INDEX idx_private_user_memory_category ON private_user_memory(category);
CREATE INDEX idx_private_user_memory_tags ON private_user_memory USING GIN(tags);

CREATE TRIGGER update_private_user_memory_updated_at
  BEFORE UPDATE ON private_user_memory
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Application Categories & Templates
-- ===========================================

CREATE TABLE application_categories (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  slug TEXT NOT NULL UNIQUE,
  name_en TEXT NOT NULL,
  name_hi TEXT NOT NULL,
  name_te TEXT NOT NULL,
  name_bn TEXT NOT NULL,
  description_en TEXT,
  description_hi TEXT,
  description_te TEXT,
  description_bn TEXT,
  icon TEXT,
  parent_id UUID REFERENCES application_categories(id),
  category_type application_category_type NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  is_emergency BOOLEAN NOT NULL DEFAULT FALSE,
  emergency_resources JSONB DEFAULT '{}',
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_application_categories_parent_id ON application_categories(parent_id);
CREATE INDEX idx_application_categories_type ON application_categories(category_type);
CREATE INDEX idx_application_categories_active ON application_categories(is_active);
CREATE INDEX idx_application_categories_emergency ON application_categories(is_emergency);

CREATE TRIGGER update_application_categories_updated_at
  BEFORE UPDATE ON application_categories
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TABLE application_templates (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  category_id UUID NOT NULL REFERENCES application_categories(id) ON DELETE CASCADE,
  slug TEXT NOT NULL UNIQUE,
  title_en TEXT NOT NULL,
  title_hi TEXT NOT NULL,
  title_te TEXT NOT NULL,
  title_bn TEXT NOT NULL,
  description_en TEXT,
  description_hi TEXT,
  description_te TEXT,
  description_bn TEXT,
  template_content_en TEXT NOT NULL, -- Markdown with placeholders
  template_content_hi TEXT NOT NULL,
  template_content_te TEXT NOT NULL,
  template_content_bn TEXT NOT NULL,
  required_fields JSONB NOT NULL DEFAULT '[]', -- Field definitions with validation
  optional_fields JSONB NOT NULL DEFAULT '[]',
  evidence_checklist_en TEXT[],
  evidence_checklist_hi TEXT[],
  evidence_checklist_te TEXT[],
  evidence_checklist_bn TEXT[],
  authority_suggestion JSONB, -- Suggested authority based on jurisdiction
  applicable_laws JSONB DEFAULT '[]', -- Array of legal source references
  status application_template_status NOT NULL DEFAULT 'draft',
  version INTEGER NOT NULL DEFAULT 1,
  previous_version_id UUID REFERENCES application_templates(id),
  review_notes TEXT,
  reviewed_by UUID REFERENCES profiles(id),
  reviewed_at TIMESTAMPTZ,
  published_at TIMESTAMPTZ,
  usage_count INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_application_templates_category_id ON application_templates(category_id);
CREATE INDEX idx_application_templates_status ON application_templates(status);
CREATE INDEX idx_application_templates_slug ON application_templates(slug);

CREATE TRIGGER update_application_templates_updated_at
  BEFORE UPDATE ON application_templates
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TABLE generated_applications (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  template_id UUID REFERENCES application_templates(id) ON DELETE SET NULL,
  category_id UUID REFERENCES application_categories(id) ON DELETE SET NULL,
  title TEXT NOT NULL,
  content TEXT NOT NULL, -- Final filled content
  language TEXT NOT NULL DEFAULT 'en' CHECK (language IN ('en', 'hi', 'te', 'bn')),
  filled_fields JSONB NOT NULL DEFAULT '{}',
  missing_fields TEXT[] DEFAULT '{}',
  evidence_checklist JSONB DEFAULT '{}',
  authority_info JSONB,
  status generated_application_status NOT NULL DEFAULT 'draft',
  version INTEGER NOT NULL DEFAULT 1,
  previous_version_id UUID REFERENCES generated_applications(id),
  credits_charged INTEGER NOT NULL DEFAULT 0,
  payment_id UUID REFERENCES payments(id),
  downloaded_at TIMESTAMPTZ,
  finalized_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  submitted_to TEXT,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX idx_generated_applications_user_id ON generated_applications(user_id);
CREATE INDEX idx_generated_applications_template_id ON generated_applications(template_id);
CREATE INDEX idx_generated_applications_status ON generated_applications(status);
CREATE INDEX idx_generated_applications_created_at ON generated_applications(created_at DESC);

CREATE TRIGGER update_generated_applications_updated_at
  BEFORE UPDATE ON generated_applications
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Legal Knowledge Base (Layer 1)
-- ===========================================

CREATE TABLE legal_sources (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  source_type legal_source_type NOT NULL,
  title_en TEXT NOT NULL,
  title_hi TEXT,
  title_te TEXT,
  title_bn TEXT,
  act_name TEXT, -- e.g., "Bharatiya Nyaya Sanhita, 2023"
  act_number TEXT, -- e.g., "Act 45 of 2023"
  section_number TEXT, -- e.g., "Section 302"
  section_heading TEXT,
  jurisdiction TEXT DEFAULT 'India',
  state TEXT, -- For state-specific laws
  full_text_en TEXT,
  full_text_hi TEXT,
  full_text_te TEXT,
  full_text_bn TEXT,
  summary_en TEXT,
  summary_hi TEXT,
  summary_te TEXT,
  summary_bn TEXT,
  official_url TEXT,
  gazette_url TEXT,
  india_code_url TEXT,
  publication_date DATE,
  effective_date DATE,
  commencement_notification TEXT,
  repealed BOOLEAN NOT NULL DEFAULT FALSE,
  repealed_date DATE,
  superseded_by UUID REFERENCES legal_sources(id),
  version INTEGER NOT NULL DEFAULT 1,
  previous_version_id UUID REFERENCES legal_sources(id),
  tags TEXT[] DEFAULT '{}',
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_legal_sources_type ON legal_sources(source_type);
CREATE INDEX idx_legal_sources_act_name ON legal_sources(act_name);
CREATE INDEX idx_legal_sources_section ON legal_sources(section_number);
CREATE INDEX idx_legal_sources_jurisdiction ON legal_sources(jurisdiction);
CREATE INDEX idx_legal_sources_state ON legal_sources(state);
CREATE INDEX idx_legal_sources_effective_date ON legal_sources(effective_date);
CREATE INDEX idx_legal_sources_tags ON legal_sources USING GIN(tags);
CREATE INDEX idx_legal_sources_search ON legal_sources USING GIN(
  to_tsvector('english', coalesce(title_en, '') || ' ' || coalesce(full_text_en, '') || ' ' || coalesce(summary_en, ''))
);

CREATE TRIGGER update_legal_sources_updated_at
  BEFORE UPDATE ON legal_sources
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- Legal Amendments
CREATE TABLE legal_amendments (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  source_id UUID NOT NULL REFERENCES legal_sources(id) ON DELETE CASCADE,
  amendment_type TEXT NOT NULL, -- 'insert', 'delete', 'modify', 'rename'
  old_text TEXT,
  new_text TEXT,
  description_en TEXT,
  description_hi TEXT,
  description_te TEXT,
  description_bn TEXT,
  notification_number TEXT,
  notification_date DATE,
  effective_date DATE,
  official_url TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_legal_amendments_source_id ON legal_amendments(source_id);
CREATE INDEX idx_legal_amendments_effective_date ON legal_amendments(effective_date);

-- ===========================================
-- Approved Answer Cache (Layer 2)
-- ===========================================

CREATE TABLE approved_answers (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  question_hash TEXT NOT NULL, -- Hash of normalized question
  question_en TEXT NOT NULL,
  question_hi TEXT,
  question_te TEXT,
  question_bn TEXT,
  answer_en TEXT NOT NULL,
  answer_hi TEXT,
  answer_te TEXT,
  answer_bn TEXT,
  language TEXT NOT NULL DEFAULT 'en' CHECK (language IN ('en', 'hi', 'te', 'bn')),
  category TEXT,
  jurisdiction_state TEXT,
  jurisdiction_district TEXT,
  applicable_law_version JSONB, -- {act: version, date: effective_date}
  required_facts JSONB DEFAULT '[]', -- Facts that must match for cache hit
  excluded_facts JSONB DEFAULT '[]', -- Facts that would invalidate cache
  source_references UUID[] DEFAULT '{}', -- References to legal_sources
  confidence_score DECIMAL(3,2) NOT NULL DEFAULT 1.00, -- 0.00 to 1.00
  verification_status legal_verification_status NOT NULL DEFAULT 'pending',
  verified_by UUID REFERENCES profiles(id),
  verified_at TIMESTAMPTZ,
  review_notes TEXT,
  expires_at TIMESTAMPTZ, -- For time-sensitive answers
  hit_count INTEGER NOT NULL DEFAULT 0,
  last_hit_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX idx_approved_answers_question_hash ON approved_answers(question_hash);
CREATE INDEX idx_approved_answers_category ON approved_answers(category);
CREATE INDEX idx_approved_answers_jurisdiction ON approved_answers(jurisdiction_state, jurisdiction_district);
CREATE INDEX idx_approved_answers_verification ON approved_answers(verification_status);
CREATE INDEX idx_approved_answers_expires_at ON approved_answers(expires_at) WHERE expires_at IS NOT NULL;

CREATE TRIGGER update_approved_answers_updated_at
  BEFORE UPDATE ON approved_answers
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- Answer Embeddings for Semantic Search
CREATE TABLE answer_embeddings (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  answer_id UUID NOT NULL REFERENCES approved_answers(id) ON DELETE CASCADE,
  language TEXT NOT NULL CHECK (language IN ('en', 'hi', 'te', 'bn')),
  embedding VECTOR(1536), -- OpenAI text-embedding-3-small dimension
  content_hash TEXT NOT NULL, -- Hash of the text that was embedded
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_answer_embeddings_answer_id ON answer_embeddings(answer_id);
CREATE INDEX idx_answer_embeddings_language ON answer_embeddings(language);
-- HNSW index for vector similarity search (run after data insertion)
-- CREATE INDEX idx_answer_embeddings_vector ON answer_embeddings USING hnsw (embedding vector_cosine_ops);

-- ===========================================
-- Legal Update Monitoring
-- ===========================================

CREATE TABLE legal_update_jobs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  source_name TEXT NOT NULL, -- e.g., 'indiacode', 'egazette', 'mha', 'rbi'
  source_url TEXT NOT NULL,
  source_type TEXT NOT NULL, -- 'api', 'rss', 'sitemap', 'html', 'manual'
  schedule_cron TEXT, -- e.g., '0 6 * * *' for daily 6 AM
  last_run_at TIMESTAMPTZ,
  last_success_at TIMESTAMPTZ,
  last_failure_at TIMESTAMPTZ,
  last_failure_reason TEXT,
  consecutive_failures INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  configuration JSONB DEFAULT '{}',
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_legal_update_jobs_active ON legal_update_jobs(is_active);
CREATE INDEX idx_legal_update_jobs_last_run ON legal_update_jobs(last_run_at);

CREATE TRIGGER update_legal_update_jobs_updated_at
  BEFORE UPDATE ON legal_update_jobs
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TABLE legal_updates (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  job_id UUID NOT NULL REFERENCES legal_update_jobs(id) ON DELETE CASCADE,
  source_document_url TEXT NOT NULL,
  source_document_hash TEXT NOT NULL,
  title_en TEXT,
  title_hi TEXT,
  title_te TEXT,
  title_bn TEXT,
  summary_en TEXT,
  summary_hi TEXT,
  summary_te TEXT,
  summary_bn TEXT,
  affected_sources UUID[] DEFAULT '{}', -- legal_sources IDs
  affected_answers UUID[] DEFAULT '{}', -- approved_answers IDs
  affected_templates UUID[] DEFAULT '{}', -- application_templates IDs
  status legal_update_status NOT NULL DEFAULT 'detected',
  change_details JSONB DEFAULT '{}',
  reviewed_by UUID REFERENCES profiles(id),
  reviewed_at TIMESTAMPTZ,
  review_notes TEXT,
  published_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_legal_updates_job_id ON legal_updates(job_id);
CREATE INDEX idx_legal_updates_status ON legal_updates(status);
CREATE INDEX idx_legal_updates_source_hash ON legal_updates(source_document_hash);
CREATE INDEX idx_legal_updates_created_at ON legal_updates(created_at DESC);

CREATE TRIGGER update_legal_updates_updated_at
  BEFORE UPDATE ON legal_updates
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Authority Directory
-- ===========================================

CREATE TABLE authorities (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name_en TEXT NOT NULL,
  name_hi TEXT,
  name_te TEXT,
  name_bn TEXT,
  type authority_type NOT NULL,
  department TEXT,
  state TEXT,
  district TEXT,
  city TEXT,
  village TEXT,
  pincode TEXT,
  address_en TEXT,
  address_hi TEXT,
  address_te TEXT,
  address_bn TEXT,
  phone TEXT,
  email TEXT,
  website TEXT,
  jurisdiction_description_en TEXT,
  jurisdiction_description_hi TEXT,
  jurisdiction_description_te TEXT,
  jurisdiction_description_bn TEXT,
  complaint_process_en TEXT,
  complaint_process_hi TEXT,
  complaint_process_te TEXT,
  complaint_process_bn TEXT,
  source_url TEXT,
  last_verified_at TIMESTAMPTZ,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  is_official BOOLEAN NOT NULL DEFAULT TRUE,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_authorities_type ON authorities(type);
CREATE INDEX idx_authorities_state ON authorities(state);
CREATE INDEX idx_authorities_district ON authorities(district);
CREATE INDEX idx_authorities_pincode ON authorities(pincode);
CREATE INDEX idx_authorities_active ON authorities(is_active);
CREATE INDEX idx_authorities_search ON authorities USING GIN(
  to_tsvector('english', coalesce(name_en, '') || ' ' || coalesce(department, '') || ' ' || coalesce(address_en, ''))
);

CREATE TRIGGER update_authorities_updated_at
  BEFORE UPDATE ON authorities
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- Document Analyser
-- ===========================================

CREATE TABLE user_documents (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  conversation_id UUID REFERENCES conversations(id) ON DELETE SET NULL,
  file_name TEXT NOT NULL,
  file_path TEXT NOT NULL, -- Supabase Storage path
  file_size INTEGER NOT NULL,
  mime_type TEXT NOT NULL,
  document_type document_type NOT NULL DEFAULT 'other',
  title TEXT,
  description TEXT,
  language TEXT CHECK (language IN ('en', 'hi', 'te', 'bn')),
  extracted_text TEXT,
  extracted_metadata JSONB DEFAULT '{}',
  analysis_status document_analysis_status NOT NULL DEFAULT 'pending',
  analysis_result JSONB,
  analysis_error TEXT,
  credits_charged INTEGER NOT NULL DEFAULT 0,
  payment_id UUID REFERENCES payments(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX idx_user_documents_user_id ON user_documents(user_id);
CREATE INDEX idx_user_documents_conversation_id ON user_documents(conversation_id);
CREATE INDEX idx_user_documents_type ON user_documents(document_type);
CREATE INDEX idx_user_documents_status ON user_documents(analysis_status);
CREATE INDEX idx_user_documents_created_at ON user_documents(created_at DESC);

CREATE TRIGGER update_user_documents_updated_at
  BEFORE UPDATE ON user_documents
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ===========================================
-- AI Usage Logging
-- ===========================================

CREATE TABLE ai_usage_logs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  conversation_id UUID REFERENCES conversations(id) ON DELETE SET NULL,
  message_id UUID REFERENCES messages(id) ON DELETE SET NULL,
  provider TEXT NOT NULL, -- 'openai', 'anthropic', etc.
  model TEXT NOT NULL,
  operation TEXT NOT NULL, -- 'chat', 'embedding', 'classification', 'extraction'
  prompt_tokens INTEGER NOT NULL DEFAULT 0,
  completion_tokens INTEGER NOT NULL DEFAULT 0,
  total_tokens INTEGER NOT NULL DEFAULT 0,
  estimated_cost_usd DECIMAL(10,6) NOT NULL DEFAULT 0,
  latency_ms INTEGER,
  status TEXT NOT NULL, -- 'success', 'error', 'timeout'
  error_message TEXT,
  cache_hit BOOLEAN NOT NULL DEFAULT FALSE,
  cache_key TEXT,
  metadata JSONB DEFAULT '{}',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_ai_usage_logs_user_id ON ai_usage_logs(user_id);
CREATE INDEX idx_ai_usage_logs_conversation_id ON ai_usage_logs(conversation_id);
CREATE INDEX idx_ai_usage_logs_provider_model ON ai_usage_logs(provider, model);
CREATE INDEX idx_ai_usage_logs_operation ON ai_usage_logs(operation);
CREATE INDEX idx_ai_usage_logs_created_at ON ai_usage_logs(created_at DESC);
CREATE INDEX idx_ai_usage_logs_cache_hit ON ai_usage_logs(cache_hit);

-- ===========================================
-- Feedback & Reports
-- ===========================================

CREATE TABLE ai_feedback_reports (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  conversation_id UUID REFERENCES conversations(id) ON DELETE SET NULL,
  message_id UUID REFERENCES messages(id) ON DELETE SET NULL,
  type TEXT NOT NULL, -- 'inaccurate', 'hallucination', 'missing_citation', 'wrong_jurisdiction', 'outdated', 'other'
  severity TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high', 'critical')),
  description TEXT NOT NULL,
  expected_answer TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'investigating', 'resolved', 'dismissed')),
  resolved_by UUID REFERENCES profiles(id),
  resolved_at TIMESTAMPTZ,
  resolution_notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_ai_feedback_user_id ON ai_feedback_reports(user_id);
CREATE INDEX idx_ai_feedback_status ON ai_feedback_reports(status);
CREATE INDEX idx_ai_feedback_type ON ai_feedback_reports(type);
CREATE INDEX idx_ai_feedback_created_at ON ai_feedback_reports(created_at DESC);

-- ===========================================
-- Admin Audit Logs
-- ===========================================

CREATE TABLE admin_audit_logs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  admin_id UUID NOT NULL REFERENCES profiles(id) ON DELETE SET NULL,
  action admin_action_type NOT NULL,
  target_type TEXT NOT NULL, -- table/entity name
  target_id UUID,
  old_values JSONB,
  new_values JSONB,
  reason TEXT,
  ip_address INET,
  user_agent TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_admin_audit_admin_id ON admin_audit_logs(admin_id);
CREATE INDEX idx_admin_audit_target ON admin_audit_logs(target_type, target_id);
CREATE INDEX idx_admin_audit_action ON admin_audit_logs(action);
CREATE INDEX idx_admin_audit_created_at ON admin_audit_logs(created_at DESC);

-- ===========================================
-- Row Level Security (RLS)
-- ===========================================

-- Enable RLS on all tables
ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE credit_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE private_user_memory ENABLE ROW LEVEL SECURITY;
ALTER TABLE generated_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_usage_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_feedback_reports ENABLE ROW LEVEL SECURITY;

-- Profiles: Users can read/update own profile, admins can read all
CREATE POLICY "Users can view own profile" ON profiles
  FOR SELECT USING (auth.uid() = id);

CREATE POLICY "Users can update own profile" ON profiles
  FOR UPDATE USING (auth.uid() = id);

CREATE POLICY "Admins can view all profiles" ON profiles
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

CREATE POLICY "Admins can update all profiles" ON profiles
  FOR UPDATE USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

-- Credit transactions: Users can view own
CREATE POLICY "Users can view own credit transactions" ON credit_transactions
  FOR SELECT USING (auth.uid() = user_id);

-- Payments: Users can view own
CREATE POLICY "Users can view own payments" ON payments
  FOR SELECT USING (auth.uid() = user_id);

-- Conversations: Users can CRUD own
CREATE POLICY "Users can view own conversations" ON conversations
  FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY "Users can insert own conversations" ON conversations
  FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update own conversations" ON conversations
  FOR UPDATE USING (auth.uid() = user_id);

CREATE POLICY "Users can delete own conversations" ON conversations
  FOR DELETE USING (auth.uid() = user_id);

-- Messages: Users can CRUD own conversation messages
CREATE POLICY "Users can view messages in own conversations" ON messages
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM conversations WHERE id = conversation_id AND user_id = auth.uid())
  );

CREATE POLICY "Users can insert messages in own conversations" ON messages
  FOR INSERT WITH CHECK (
    EXISTS (SELECT 1 FROM conversations WHERE id = conversation_id AND user_id = auth.uid())
  );

-- Private user memory: Users can CRUD own
CREATE POLICY "Users can manage own private memory" ON private_user_memory
  FOR ALL USING (auth.uid() = user_id);

-- Generated applications: Users can CRUD own
CREATE POLICY "Users can manage own generated applications" ON generated_applications
  FOR ALL USING (auth.uid() = user_id);

-- User documents: Users can CRUD own
CREATE POLICY "Users can manage own documents" ON user_documents
  FOR ALL USING (auth.uid() = user_id);

-- AI usage logs: Users can view own, admins can view all
CREATE POLICY "Users can view own AI usage logs" ON ai_usage_logs
  FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY "Admins can view all AI usage logs" ON ai_usage_logs
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

-- Feedback reports: Users can create/view own
CREATE POLICY "Users can create feedback reports" ON ai_feedback_reports
  FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can view own feedback reports" ON ai_feedback_reports
  FOR SELECT USING (auth.uid() = user_id);

-- Public read access for reference data
-- Application categories
ALTER TABLE application_categories ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view active categories" ON application_categories
  FOR SELECT USING (is_active = TRUE);

-- Application templates
ALTER TABLE application_templates ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view published templates" ON application_templates
  FOR SELECT USING (status = 'published');

-- Legal sources
ALTER TABLE legal_sources ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view legal sources" ON legal_sources
  FOR SELECT USING (TRUE);

-- Approved answers
ALTER TABLE approved_answers ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view verified answers" ON approved_answers
  FOR SELECT USING (verification_status = 'verified');

-- Authorities
ALTER TABLE authorities ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view active authorities" ON authorities
  FOR SELECT USING (is_active = TRUE);

-- Legal update jobs (admin only)
ALTER TABLE legal_update_jobs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Admins can manage update jobs" ON legal_update_jobs
  FOR ALL USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

-- Legal updates (admin only for management, public for published)
ALTER TABLE legal_updates ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Public can view published legal updates" ON legal_updates
  FOR SELECT USING (status = 'published');

CREATE POLICY "Admins can manage legal updates" ON legal_updates
  FOR ALL USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

-- Admin audit logs (admin only)
ALTER TABLE admin_audit_logs ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Admins can view audit logs" ON admin_audit_logs
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role IN ('admin', 'super_admin'))
  );

-- ===========================================
-- Helper Functions
-- ===========================================

-- Function to get user's credit balance
CREATE OR REPLACE FUNCTION get_user_credits(user_uuid UUID)
RETURNS INTEGER AS $$
DECLARE
  balance INTEGER;
BEGIN
  SELECT credits_balance INTO balance FROM profiles WHERE id = user_uuid;
  RETURN COALESCE(balance, 0);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to deduct credits atomically
CREATE OR REPLACE FUNCTION deduct_user_credits(
  user_uuid UUID,
  amount INTEGER,
  description TEXT,
  ref_id UUID DEFAULT NULL,
  ref_type TEXT DEFAULT NULL
)
RETURNS BOOLEAN AS $$
DECLARE
  current_balance INTEGER;
BEGIN
  -- Lock the row for update
  SELECT credits_balance INTO current_balance
  FROM profiles
  WHERE id = user_uuid
  FOR UPDATE;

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
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to add credits atomically
CREATE OR REPLACE FUNCTION add_user_credits(
  user_uuid UUID,
  amount INTEGER,
  type credit_transaction_type,
  description TEXT,
  ref_id UUID DEFAULT NULL,
  ref_type TEXT DEFAULT NULL
)
RETURNS VOID AS $$
DECLARE
  current_balance INTEGER;
BEGIN
  SELECT credits_balance INTO current_balance
  FROM profiles
  WHERE id = user_uuid
  FOR UPDATE;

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
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to create conversation with initial message
CREATE OR REPLACE FUNCTION create_conversation_with_message(
  p_user_id UUID,
  p_title TEXT,
  p_language TEXT,
  p_category TEXT,
  p_initial_message TEXT,
  p_initial_role message_role DEFAULT 'user'
)
RETURNS UUID AS $$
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
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to get normalized question hash for cache lookup
CREATE OR REPLACE FUNCTION normalize_question(question TEXT, language TEXT)
RETURNS TEXT AS $$
BEGIN
  RETURN md5(lower(regexp_replace(question, '\s+', ' ', 'g')) || '|' || language);
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- ===========================================
-- Triggers for Auto-updates
-- ===========================================

-- Update conversation message_count and last_message_at on message insert
CREATE OR REPLACE FUNCTION update_conversation_on_message()
RETURNS TRIGGER AS $$
BEGIN
  UPDATE conversations
  SET message_count = message_count + 1,
      last_message_at = NEW.created_at,
      updated_at = NOW()
  WHERE id = NEW.conversation_id;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_update_conversation_on_message
  AFTER INSERT ON messages
  FOR EACH ROW EXECUTE FUNCTION update_conversation_on_message();

-- ===========================================
-- Initial Data: Application Categories
-- ===========================================

INSERT INTO application_categories (slug, name_en, name_hi, name_te, name_bn, description_en, description_hi, description_te, description_bn, icon, category_type, sort_order, is_emergency, emergency_resources) VALUES
('land-property', 'Land, Property & Revenue', 'भूमि, संपत्ति और राजस्व', 'భూమి, సంపత్తి మరియు రేవెన్యూ', 'ভূমি, সম্পত্তি ও রাজস্ব', 'Land disputes, mutation, records correction, encroachment, revenue matters', 'भूमि विवाद, म्यूटेशन, रिकॉर्ड सुधार, अतिक्रमण, राजस्व मामले', 'భూమి వివాదాలు, మ్యూటేషన్, రికార్డు సవరులు, అధిగ్రహణ, రేవిన్యూ మాముల్లు', 'ভূমি বিবাদ, মিউটেশন, রেকর্ড সংশোধন, অধিক্রমণ, রাজস্ব বিষয়', 'land-plot', 'land_property', 1, FALSE, '{}'),
('police-safety', 'Police & Personal Safety', 'पुलिस और व्यक्तिगत सुरक्षा', 'పోలీస్ మరియు వ్యక్తిగత సురక్ష', 'পুলিশ ও ব্যক্তিগত নিরাপত্তা', 'Assault, threats, harassment, domestic violence, theft, missing persons', 'हमला, धमकी, उत्पीड़न, घरेलू हिंसा, चोरी, लापता व्यक्ति', 'దాడి, ధమకీలు, урвле, గృహ హింస, దొంగతనం, లేПрезణమينيات', 'আক্রমণ, হুমকি, ഉപদ্রব, পারিবারিক হিংসা, চুরি, लাপাতা ব্যক্তি', 'shield-alert', 'police_safety', 2, TRUE, '{"helplines": ["112", "100", "1091"]}'),
('cybercrime', 'Cybercrime & Digital Fraud', 'साइबर अपराध और डिजिटल धोखाधड़ी', 'సైబర్ అపరాధం మరియు డిజిటల్ మోషణ', 'সাইবার অপরাধ ও ডিজিটাল প্রতারণা', 'UPI fraud, phishing, identity theft, online scams, social media blackmail', 'UPI धोखाधड़ी, फिशिंग, पहचान चोरी, ऑनलाइन घोटाले, सोशल मीडिया ब्लैकमेल', 'UPI మోషణ, ఫిషింగ్, గుర్తులగు దొంగతనం, ఆన్‌లైన్ స్కామ్స్, సోషల్ మీడియా బ్లాక్‌మేల్', 'UPI প্রতারণা, ফিশিং, পরিচয় চুরি, অনলাইন স্ক্যাম, সোশ্যাল মিডিয়া ব্ল্যাকমেইল', 'bug-off', 'cybercrime', 3, TRUE, '{"helplines": ["1930"], "portal": "https://cybercrime.gov.in/"}'),
('banking-finance', 'Banking & Financial Grievances', 'बैंकिंग और वित्तीय शिकायतें', 'బ్యాంకింగ్ మరియు ఆర్థిక ఫిర్యాదులు', 'ব্যাংকিং ও আর্থিক অভিযোগ', 'Account freeze, unauthorized transactions, loan harassment, RBI ombudsman', 'खाता फ्रीज, अनधिकृत लेनदेन, ऋण उत्पीड़न, RBI लोकपाल', 'ఖాతా ఫ్రీజ్, అనుమతнице Украինా, రుణ హinkle, RBI ఓమ్బాడ్‌మన్', 'খাতা ফ্রিজ, অনুমতিহীন লেনদেন, ঋণ হিংসা, RBI অম্বুডসম্যান', 'banknote', 'banking_finance', 4, TRUE, '{"helplines": ["1930"], "portal": "https://cms.rbi.org.in/"}'),
('consumer', 'Consumer Complaints', 'उपभोक्ता शिकायतें', 'ఉపభోక్తా ఫిర్యాదులు', 'উপভোক্তা অভিযোগ', 'Defective products, refund refusal, misleading ads, warranty disputes', 'दोषपूर्ण उत्पाद, रिफंड इनकार, भ्रामक विज्ञापन, वारंटी विवाद', 'దోషपूर्ण ఉత్పత్తులు, రీఫండ్ ఇనకారు, మోషనomic Quảng cáo, 와రంటీ వివాదాలు', 'ত্রুটিপূর্ণ পণ্য, রিফান্ড অস্বীকৃতি, ভ্রান্ত বিজ্ঞাপন, ওয়ারান্টি বিবাদ', 'shopping-bag', 'consumer', 5, FALSE, '{}'),
('electricity-utility', 'Electricity & Utility Complaints', 'बिजली और उपयोगिता शिकायतें', 'విద్యుత్ మరియు వినియోగదారులు ఫిర్యాదులు', 'বিদ্যুৎ ও উপযোগী সেবা অভিযোগ', 'Excessive bills, wrong meter reading, disconnection, delayed connection', 'अत्यधिक बिल, गलत मीटर रीडिंग, कनेक्शन काटना, देरी से कनेक्शन', 'అతిగా బిల్లులు, తప్పు మీటర్ రీడింగ్, డిస్కানెక్షన్,ద్దেরికో నెక్షన్', 'অতিরিক্ত বিল, ভুল মিটার রিডিং, সংযোগ বিচ্ছেদ, দেরী সংযোগ', 'zap', 'electricity_utility', 6, FALSE, '{}'),
('money-recovery', 'Money Recovery & Financial Disputes', 'धन वसूली और वित्तीय विवाद', 'డబ్బు వసూली మరియు ఆర్థిక వివాదాలు', 'প creía উদ্ধার ও আর্থিক বিবাদ', 'Unpaid loans, cheque bounce, legal notices, demand letters', 'बकाया ऋण, चेक बाउंस, कानूनी नोटिस, मांग पत्र', 'తిరుగудలేని రుణాలు, చెక్ బౌన్స్, చట్ట నోటీసులు, డిమాండ్ లేటర్లు', 'বকেয়া ঋণ, চেক বাউন্স, আইনি নোটিশ, দাবি পত্র', 'coins', 'money_recovery', 7, FALSE, '{}'),
('government-service', 'Government & Public Service Grievances', 'सरकारी और सार्वजनिक सेवा शिकायतें', 'ప్రభుత్వ మరియు పబ్లిక్ సేవ ఫిర్యాదులు', 'সরকারি ও সর্বজনীন সেবা অভিযোগ', 'Delayed services, RTI, pension, certificates, public servant misconduct', 'सेवा में देरी, RTI, पेंशन, प्रमाण पत्र, लोक सेवक कदाचार', 'దెरी 텔jillo, RTI, పెൻషన్, సర్టిఫికేట్లు, పబ్లిక్ సర్వెంట్ మిస்கandria', 'বিলম্বিত সেবা, RTI, পেনশন, সনদ, الحكومية কর্মচারীদের দুরাচরণ', 'building-2', 'government_service', 8, FALSE, '{}'),
('custom', 'Custom Application', 'कस्टम आवेदन', 'కస్టమ్ అప్లికేషన్', 'কাস্টম আবেদন', 'Describe your problem in your own words', 'अपनी समस्या को अपने शब्दों में बताएं', 'మీ సమస్యను మీ స్వంత పదాల్లో వివరించండি', 'আপনার সমস্যাটি আপনার নিজের ভাষায় বর্ণনা করুন', 'file-text', 'custom', 9, FALSE, '{}');

-- ===========================================
-- Initial Data: Emergency Authorities
-- ===========================================

INSERT INTO authorities (name_en, name_hi, name_te, name_bn, type, department, state, district, city, pincode, address_en, phone, email, website, jurisdiction_description_en, is_official, source_url, last_verified_at) VALUES
('National Emergency Number', 'राष्ट्रीय आपातकालीन नंबर', 'జాతీయ అత్యవసర నంబర్', 'জাতীয় জরুরি নম্বর', 'police', 'Ministry of Home Affairs', 'India', NULL, NULL, NULL, 'Available nationwide', '112', NULL, 'https://112.gov.in/', 'Single emergency number for police, fire, ambulance across India', TRUE, 'https://112.gov.in/', NOW()),
('National Cyber Crime Reporting Portal', 'राष्ट्रीय साइबर अपराध रिपोर्टिंग पोर्टल', 'జాతీయ సైబర్ అపరాధ నివేదన పోర్టల్', 'জাতীয় সাইবার অপরাধ রিপোর্টিং পোর্টাল', 'cybercrime', 'Ministry of Home Affairs', 'India', NULL, NULL, NULL, 'Online portal', '1930', 'helpdesk@cybercrime.gov.in', 'https://cybercrime.gov.in/', 'Report all types of cybercrimes including financial fraud', TRUE, 'https://cybercrime.gov.in/', NOW()),
('National Consumer Helpline', 'राष्ट्रीय उपभोक्ता हेल्पलाइन', 'జాతీయ ఉపభోక్తా హెల్ప్‌లైన్', 'জাতীয় উপভোক্তা হেল্পলাইন', 'consumer', 'Department of Consumer Affairs', 'India', NULL, NULL, NULL, 'Available nationwide', '1800-11-4000', 'consumerhelpline@gov.in', 'https://consumerhelpline.gov.in/', 'Consumer grievances for goods and services', TRUE, 'https://consumerhelpline.gov.in/', NOW()),
('RBI Integrated Ombudsman Scheme', 'RBI एकीकृत लोकपाल योजना', 'RBI సంస్థిత ఓమ్బూడ్‌మాన్ స్కీమ్', 'RBI একত্রিত অম্বুডসম্যান স্কিম', 'banking', 'Reserve Bank of India', 'India', NULL, NULL, NULL, 'Online complaint management system', NULL, 'crc@rbi.org.in', 'https://cms.rbi.org.in/', 'Banking complaints against RBI-regulated entities', TRUE, 'https://cms.rbi.org.in/', NOW()),
('National Legal Services Authority (NALSA)', 'राष्ट्रीय कानूनी सेवा प्राधिकरण', 'జాతీయ చట్ట సేవাধికార кандидаడు', 'জাতীয় আইনি সেবা প্রাধিকার', 'legal_aid', 'Ministry of Law and Justice', 'India', NULL, NULL, NULL, '12/11, Jam Nagar House, Shahjahan Road, New Delhi', '011-23382778', 'nalsa@gov.in', 'https://nalsa.gov.in/', 'Free legal aid for eligible persons across India', TRUE, 'https://nalsa.gov.in/', NOW()),
('Childline India', 'चाइल्डलाइन इंडिया', 'చైల్డ్‌లైన్ ఇండియా', 'চাইল্ডলাইন इंडিয়া', 'police', 'Ministry of Women and Child Development', 'India', NULL, NULL, NULL, 'Available nationwide', '1098', 'info@childlineindia.org', 'https://childlineindia.org/', '24/7 helpline for children in distress', TRUE, 'https://childlineindia.org/', NOW());

-- ===========================================
-- Indexes for Performance
-- ===========================================

-- Composite indexes for common query patterns
CREATE INDEX idx_conversations_user_status ON conversations(user_id, status);
CREATE INDEX idx_messages_conversation_created ON messages(conversation_id, created_at);
CREATE INDEX idx_generated_applications_user_status ON generated_applications(user_id, status);
CREATE INDEX idx_user_documents_user_status ON user_documents(user_id, analysis_status);
CREATE INDEX idx_approved_answers_category_jurisdiction ON approved_answers(category, jurisdiction_state, jurisdiction_district);

-- ===========================================
-- Comments
-- ===========================================

COMMENT ON TABLE profiles IS 'Extended user profiles with role, subscription, credits, and preferences';
COMMENT ON TABLE credit_transactions IS 'Immutable ledger of all credit movements';
COMMENT ON TABLE payments IS 'Payment records with provider details and webhook tracking';
COMMENT ON TABLE conversations IS 'User conversation sessions with AI assistant';
COMMENT ON TABLE messages IS 'Individual messages within conversations';
COMMENT ON TABLE private_user_memory IS 'Layer 3: Private per-user facts, preferences, and context';
COMMENT ON TABLE application_categories IS 'Hierarchical categories for complaint/application templates';
COMMENT ON TABLE application_templates IS 'Multilingual templates with field definitions and evidence checklists';
COMMENT ON TABLE generated_applications IS 'User-filled applications with version history';
COMMENT ON TABLE legal_sources IS 'Layer 1: Verified legal knowledge repository with full metadata';
COMMENT ON TABLE approved_answers IS 'Layer 2: Pre-verified cached answers with jurisdiction awareness';
COMMENT ON TABLE answer_embeddings IS 'Vector embeddings for semantic similarity search on answers';
COMMENT ON TABLE legal_update_jobs IS 'Scheduled monitoring jobs for official legal sources';
COMMENT ON TABLE legal_updates IS 'Detected legal changes pending review and publication';
COMMENT ON TABLE authorities IS 'Verified directory of official authorities and grievance channels';
COMMENT ON TABLE user_documents IS 'Uploaded documents with OCR extraction and AI analysis';
COMMENT ON TABLE ai_usage_logs IS 'Detailed logging of all AI provider calls for cost tracking';
COMMENT ON TABLE ai_feedback_reports IS 'User-reported issues with AI responses';
COMMENT ON TABLE admin_audit_logs IS 'Immutable audit trail of all admin actions';