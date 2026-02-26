# -----------------------------------------------------------------------------
# Namespace (so Fargate profile can schedule pods here)
# -----------------------------------------------------------------------------
resource "kubernetes_namespace_v1" "karpenter" {
  metadata {
    name = var.namespace
    labels = {
      "app.kubernetes.io/name" = "karpenter"
    }
  }
}

# -----------------------------------------------------------------------------
# Karpenter Helm chart (OCI)
# -----------------------------------------------------------------------------
resource "helm_release" "karpenter" {
  name             = "karpenter"
  repository       = "oci://public.ecr.aws/karpenter"
  chart            = "karpenter"
  version          = var.karpenter_version
  namespace        = kubernetes_namespace_v1.karpenter.metadata[0].name
  create_namespace = false

  # values com yamlencode garante que tipos booleanos (featureGates) sejam passados corretamente ao Helm
  values = [
    yamlencode({
      controller = {
        image = {
          tag = var.karpenter_version
        }
        env = var.reserved_enis > 0 ? [{ name = "RESERVED_ENIS", value = tostring(var.reserved_enis) }] : []
        replicas = 1
        nodeSelector = {
          "eks.amazonaws.com/compute-type" = "fargate"
        }
        topologySpreadConstraints = []
        affinity = {
          nodeAffinity = {
            requiredDuringSchedulingIgnoredDuringExecution = {
              nodeSelectorTerms = [
                {
                  matchExpressions = [
                    {
                      key      = "eks.amazonaws.com/compute-type"
                      operator = "In"
                      values   = ["fargate"]
                    }
                  ]
                }
              ]
            }
          }
        }
      }
      serviceAccount = {
        create = true
        name   = "karpenter"
        annotations = {
          "eks.amazonaws.com/role-arn" = aws_iam_role.karpenter_controller.arn
        }
      }
      settings = merge({
        clusterName       = var.cluster_name
        clusterEndpoint   = var.cluster_endpoint
        interruptionQueue = local.interruption_queue_name_full
        featureGates = {
          reservedCapacity       = false
          staticCapacity         = false
          spotToSpotConsolidation = false
          nodeRepair             = false
          nodeOverlay            = false
        }
      }, var.reserved_enis > 0 ? { reservedENIs = tostring(var.reserved_enis) } : {})
    })
  ]

  depends_on = [
    kubernetes_namespace_v1.karpenter,
    aws_iam_role.karpenter_controller,
    aws_iam_instance_profile.karpenter_node,
    aws_eks_access_entry.karpenter_node,
    aws_sqs_queue.interruption,
  ]
}
