output "trail" {
  description = "Als Variable trail in live/management eintragen (zweiter Durchlauf)."
  value = {
    bucket      = aws_s3_bucket.trail.bucket
    kms_key_arn = aws_kms_key.trail.arn
  }
}
