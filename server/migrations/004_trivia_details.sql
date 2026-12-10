-- Milestone 7: retention trivia.
-- Pages a quiz covers and the model that wrote it, plus when each question
-- was answered (only the first answer counts).
ALTER TABLE trivia_sessions ADD COLUMN IF NOT EXISTS from_page INTEGER;
ALTER TABLE trivia_sessions ADD COLUMN IF NOT EXISTS to_page INTEGER;
ALTER TABLE trivia_sessions ADD COLUMN IF NOT EXISTS model_id TEXT;
ALTER TABLE trivia_questions ADD COLUMN IF NOT EXISTS answered_at TIMESTAMPTZ;
