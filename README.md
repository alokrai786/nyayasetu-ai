# NyayaSetu AI — India's Multilingual Legal Assistant

A production-ready, multilingual legal-tech platform built with Next.js 14, TypeScript, Tailwind CSS, and Supabase.

## 🎯 Features Implemented

### Core Platform
- **Four-language support**: Hindi (हिन्दी), English, Telugu (తెలుగు), Bengali (বাংলা)
- **Mobile-first responsive design** with professional design system
- **Secure authentication** with Supabase Auth (email/password, OAuth ready)
- **Row-level security** on all database tables
- **Credit-based monetization** (₹49 for 10 AI credits, transparent pricing)

### Legal AI Assistant (`/ask`)
- Conversational legal guidance with structured workflow
- Clarifying questions for fact collection
- Verified legal source citations
- Credit tracking (cached answers free, personalized AI uses credits)
- Emergency resource surfacing for high-risk situations

### Application & Complaint Drafting (`/applications`)
- 9 categories covering 50+ templates:
  - Land, Property & Revenue
  - Police & Personal Safety (Emergency)
  - Cybercrime & Digital Fraud (Emergency)
  - Banking & Financial Grievances (Emergency)
  - Consumer Complaints
  - Electricity & Utility Complaints
  - Money Recovery & Financial Disputes
  - Government & Public Service Grievances
  - Custom Application Generator
- Multilingual templates with field validation
- Evidence checklists and authority recommendations
- Draft editing, versioning, PDF download

### Legal Knowledge Base (`/knowledge`)
- Verified legal sources with full metadata
- Acts, sections, rules, judgments, notifications
- Official source URLs (India Code, e-Gazette, RBI, etc.)
- Semantic search ready (pgvector schema)
- BNS/BNSS/BSA (2023 laws effective July 1, 2024) properly handled

### Authority Finder (`/authorities`)
- Verified directory of official authorities
- Search by type, state, keyword
- Emergency quick-access numbers (112, 1930, 1091, 1098)
- Complaint processes and jurisdiction info

### Document Analyser (`/documents`)
- Secure file upload (PDF, JPG, PNG, WebP)
- OCR-ready architecture
- AI analysis with summaries, key info extraction
- Deadline tracking and suggested actions
- Private document storage (RLS)

### User Dashboard (`/dashboard`)
- Conversation history with credit tracking
- Application management (draft → finalized → downloaded)
- Document library with analysis status
- Credit balance and purchase flow

### Billing (`/billing`)
- AI Credit packs: ₹49/10, ₹129/30, ₹299/100
- Document drafting pricing: ₹19/₹49/₹99
- Professional lawyer plans: ₹299/₹599/₹999/month
- Razorpay test mode integration ready
- Transparent pricing, no hidden fees

### Settings (`/settings`)
- Profile management
- Notification preferences
- Theme (light/dark/system)
- Language selection
- Account security (2FA ready, data export, deletion)

### Emergency Resources (`/emergency`)
- Immediate danger: 112, 100
- Cyber fraud: 1930 + cybercrime.gov.in
- Domestic violence: 1091
- Child safety: 1098
- Mental health: Multiple helplines
- Free legal aid: NALSA/DLSA

## 🏗️ Technical Architecture

### Stack
- **Framework**: Next.js 14 (App Router, Server Components)
- **Language**: TypeScript (strict mode)
- **Styling**: Tailwind CSS with CSS variables for theming
- **Database**: Supabase (PostgreSQL + pgvector + RLS)
- **Auth**: Supabase Auth + @supabase/ssr
- **i18n**: i18next + react-i18next (4 languages, namespaced)
- **State**: Zustand + TanStack Query
- **Forms**: React Hook Form + Zod validation
- **UI**: Radix UI primitives + custom components
- **Testing**: Jest + React Testing Library

### Database Schema (Supabase)
Complete schema with 20+ tables:
- `profiles` — Extended user profiles with roles, subscriptions, credits
- `credit_transactions` — Immutable credit ledger
- `payments` — Razorpay payment records with webhook tracking
- `conversations` + `messages` — Chat history with credit tracking
- `private_user_memory` — Layer 3: Per-user private facts/preferences
- `application_categories` + `application_templates` — Multilingual template library
- `generated_applications` — User drafts with versioning
- `legal_sources` + `legal_amendments` — Layer 1: Verified legal knowledge
- `approved_answers` + `answer_embeddings` — Layer 2: Cached answers with vector search
- `legal_update_jobs` + `legal_updates` — Automated legal monitoring
- `authorities` — Verified authority directory
- `user_documents` — Uploaded documents with analysis
- `ai_usage_logs` — Detailed AI cost tracking
- `ai_feedback_reports` — User-reported AI issues
- `admin_audit_logs` — Immutable admin action trail

### Security Features
- Row Level Security on all user tables
- Server-side Supabase client for API routes
- Middleware for session refresh and security headers
- Environment variable separation (client vs server)
- Input validation with Zod
- Rate limiting ready
- Audit logging for admin actions

### Legal Accuracy Safeguards
- BNS/BNSS/BSA (post-July 2024) vs IPC/CrPC/IEA (pre-July 2024) handling
- Commencement notification tracking
- Source verification required before publishing
- Jurisdiction-aware answer caching
- Stale answer invalidation on legal updates
- Private memory never enters public cache
- Clear disclaimers: not legal advice, consult qualified advocate

## 🚀 Getting Started

### Prerequisites
- Node.js 20+
- Supabase account (free tier works)
- Razorpay account for payments (test mode)

### Installation
```bash
# Clone and install
git clone <repo>
cd nyayasetu-ai
npm install

# Copy environment variables
cp .env.example .env.local
# Fill in your Supabase and Razorpay credentials

# Run database migrations in Supabase SQL Editor
# Copy contents of supabase/schema.sql

# Start development server
npm run dev
```

### Environment Variables
See `.env.example` for all required variables:
- `NEXT_PUBLIC_SUPABASE_URL` / `NEXT_PUBLIC_SUPABASE_ANON_KEY` — Supabase project
- `SUPABASE_SERVICE_ROLE_KEY` — Server-only operations
- `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` / `RAZORPAY_WEBHOOK_SECRET` — Payments
- `OPENAI_API_KEY` or `ANTHROPIC_API_KEY` — AI provider
- `NEXTAUTH_SECRET` — Session encryption

## 🧪 Testing
```bash
# Run tests
npm test

# Run with coverage
npm run test:coverage

# Type checking
npm run type-check

# Linting
npm run lint
```

## 📁 Project Structure
```
src/
├── app/                    # Next.js App Router pages
│   ├── (auth)/            # Login, register, forgot-password
│   ├── ask/               # Legal AI Assistant
│   ├── applications/      # Complaint templates & drafting
│   ├── authorities/       # Authority finder
│   ├── billing/           # Credits, drafting pricing, subscriptions
│   ├── dashboard/         # User dashboard
│   ├── documents/         # Document upload & analysis
│   ├── emergency/         # Emergency resources
│   ├── knowledge/         # Legal knowledge base
│   ├── settings/          # User settings
│   ├── globals.css        # Global styles + Tailwind
│   ├── layout.tsx         # Root layout with providers
│   └── page.tsx           # Home page
├── components/
│   ├── ui/                # Reusable UI components (Radix-based)
│   ├── Navigation.tsx     # Main navigation with language selector
│   └── LanguageSelector.tsx
├── lib/
│   ├── i18n.ts            # i18next configuration
│   ├── supabase/          # Supabase clients (browser + server)
│   └── utils.ts           # Utility functions
├── locales/               # Translation files (en, hi, te, bn)
│   ├── common.json        # Shared translations
│   ├── auth.json          # Authentication
│   ├── nav.json           # Navigation
│   ├── legal.json         # Legal disclaimers
│   ├── emergency.json     # Emergency resources
│   └── home.json          # Home page
└── middleware.ts          # Auth refresh + security headers

supabase/
└── schema.sql             # Complete database schema
```

## 🌐 Deployment

### Vercel (Recommended)
1. Connect GitHub repo to Vercel
2. Add environment variables
3. Deploy — automatic builds on push

### Supabase
1. Run `supabase/schema.sql` in SQL Editor
2. Enable RLS (already in schema)
3. Configure Auth providers
4. Set up Storage buckets for documents

### Razorpay
1. Create test/live API keys
2. Configure webhook URL: `https://yourdomain.com/api/webhook/razorpay`
3. Add webhook secret to env

## 📋 Roadmap (Next Phases)

### Phase 3: Legal Knowledge Memory
- Semantic search with pgvector embeddings
- Exact/approximate answer cache with jurisdiction awareness
- Cache invalidation on legal updates
- AI usage cost dashboard

### Phase 4: Application Library Expansion
- 50+ fully localized templates
- Admin template management UI
- Custom field builders

### Phase 5: Personalized Drafting
- Multi-step fact collection wizard
- Real-time draft preview
- PDF generation with Indic font support

### Phase 6: Legal Update Monitoring
- Automated India Code / e-Gazette / RBI monitoring
- Admin review workflow
- Version comparison and change detection

### Phase 7: Authority Finder & Document Analyser
- Full OCR pipeline (Tesseract/Cloud Vision)
- Document summarization with citations
- Authority search by PIN code/district

### Phase 8: Monetization
- Razorpay live mode
- Webhook handling with idempotency
- Subscription management (Stripe/Razorpay)

### Phase 9: Admin Dashboard
- Legal content review workflow
- Revenue/analytics dashboard
- User management
- Audit logs

### Phase 10: Launch Readiness
- 4-language QA testing
- Security audit
- Performance optimization
- Backup/recovery procedures

## 🤝 Contributing
1. Fork the repository
2. Create feature branch
3. Make changes with tests
4. Submit PR with description

## 📄 License
Proprietary — All rights reserved. NyayaSetu AI is an independent private technology product.

## ⚖️ Legal Disclaimer
NyayaSetu AI provides general legal information for educational purposes only. It is not a law firm, does not provide legal advice, and does not create an attorney-client relationship. Consult a qualified advocate licensed in your jurisdiction for your specific legal situation.

---

**Built with ❤️ for Indian citizens seeking accessible legal help**