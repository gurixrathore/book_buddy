-- Searching the shelf by idea asks the reader's model to check which books
-- actually match; meter those calls as their own feature.
ALTER TABLE ai_usage_events DROP CONSTRAINT IF EXISTS ai_usage_events_feature_check;
ALTER TABLE ai_usage_events ADD CONSTRAINT ai_usage_events_feature_check
  CHECK (feature IN ('summary', 'trivia', 'embedding', 'idea_search'));
