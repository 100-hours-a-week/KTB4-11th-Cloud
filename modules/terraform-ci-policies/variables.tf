variable "resource_arns" {
  description = "Resource scopes supplied by the owning app-server root"
  type = object({
    backend_rollback_parameter       = string
    backend_datasource_url_parameter = string
    alb_logs                         = string
    stock_logos                      = string
    profile_images                   = string
    frontend_assets                  = string
    cloudfront_distributions         = string
    lambda                           = list(string)
    secrets                          = list(string)
    queues                           = list(string)
    ecr_public                       = list(string)
    ecr_private                      = list(string)
    ses                              = list(string)
    iam_resources                    = list(string)
    ssm_documents                    = optional(list(string), [])
    terraform_read_policy            = string
    terraform_state_access_policy    = string
    iam_accounts                     = list(string)
    pass_roles                       = list(string)
    hosted_zone                      = string
    efs_file_systems                 = list(string)
    efs_access_points                = list(string)
    efs_repman_state_name            = string
    db_fis_preflight_document        = string
  })
}

variable "fis_resource_arns" {
  description = "Optional FIS template deployment scopes; experiment execution is excluded."
  type = object({
    roles     = list(string)
    templates = string
    actions   = string
  })
  default = null
}
