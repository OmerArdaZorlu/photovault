# ---------------------------------------------------------------------------
# Database (mandatory component): DynamoDB.
#
# Chosen over a relational database for one reason: 25 GB of storage and 25
# units of capacity are free forever, not free for twelve months. On-demand
# billing on top of that means an idle app costs exactly nothing.
#
# Key design: the partition key is the signed-in user's Entra object id, so a
# query can never reach another user's rows. The isolation is structural rather
# than a filter condition someone might forget to write. The sort key begins
# with a zero-padded millisecond timestamp, which turns "newest first" into a
# plain descending query with no secondary index and no sorting in the function.
#
# Point-in-time recovery is left off on purpose: it bills for continuous backup
# storage and there is nothing here worth recovering.
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "photos" {
  name         = "${var.project}-photos"
  billing_mode = "PAY_PER_REQUEST"

  hash_key  = "userId"
  range_key = "photoId"

  # Only key attributes are declared. Everything else a photo record holds is
  # schemaless, which is the point of using a document store here.
  attribute {
    name = "userId"
    type = "S"
  }

  attribute {
    name = "photoId"
    type = "S"
  }

  # Rows expire together with the S3 objects they describe, so the table never
  # accumulates records pointing at files that no longer exist. TTL deletions
  # are not billed.
  ttl {
    attribute_name = "expiresAt"
    enabled        = true
  }

  deletion_protection_enabled = false
}
