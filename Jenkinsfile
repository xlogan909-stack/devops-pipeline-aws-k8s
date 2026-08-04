pipeline{
    agent any 

    environment{
        DOCKER_HUB_USER = 'yaseen1299'
        IMAGE_TAG = "${env.BUILD_NUMBER}"
    }

    stages{
        stage("checkout"){
            steps{
                checkout scm
            }
        }
        stage("Install Dependencies"){
            steps{
                sh "npm i"
                dir("backend"){
                    sh "npm i"
                }
            }
        }

        stage("Lint stage"){
            steps{
                sh "npm run lint"
                
            }
        }

        stage("SonarQube + Quality Gate"){

            steps{
                withSonarQubeEnv("SonarQube"){
                    sh " sonar-scanner -Dsonar.projectKey=dev-ops -Dsonar.sources=."
                }
            }


        }

        stage("Qulaity Gate"){
            steps{
                 timeout(time: 1, unit: 'HOURS') {
                script{
                    def qg = waitForQualityGate()
                    if(qg.status != "OK"){
                         error "Pipeline aborted due to quality gate failure: ${qg.status}"

                    }
                }
              }
            }
        }

     stage("Build and Push Images"){
    steps{
        sh "docker build -t ${DOCKER_HUB_USER}/frontend:${IMAGE_TAG} --build-arg VITE_API_URL=/api ."
        dir('backend'){
            sh "docker build -t ${DOCKER_HUB_USER}/backend:${IMAGE_TAG} ."
        }
        withCredentials([usernamePassword(
            
            credentialsId: 'dockerhub-creds',
            usernameVariable: 'DOCKER_USER',
            passwordVariable: 'DOCKER_PASS'
        )]) {
            sh "echo $DOCKER_PASS | docker login -u $DOCKER_USER --password-stdin"
            sh "docker push ${DOCKER_HUB_USER}/frontend:${IMAGE_TAG}"
            sh "docker push ${DOCKER_HUB_USER}/backend:${IMAGE_TAG}"
        }
    }
}

stage("Terraform Apply"){
    when{
            anyOf{
                changeset '**/*.tf'
                    changeset '**/*.tfvars'
                    changeset 'terraform/**/*'
            }
        }
    steps{
        dir("terraform"){
            sh "terraform init"
            sh 'terraform apply -auto-approve -var="allowed_ssh_cidr=157.50.183.92/32"'
        }
        
    }
}

stage("Deploy to Kubernetes") {
    steps {
        withCredentials([file(credentialsId: 'k8s-kubeconfig', variable: 'KUBECONFIG')]) {
            sh "kubectl apply -f k8s/app/"
            sh "kubectl set image deployment/backend backend=${DOCKER_HUB_USER}/backend:${IMAGE_TAG} -n todo-app"
            sh "kubectl set image deployment/frontend frontend=${DOCKER_HUB_USER}/frontend:${IMAGE_TAG} -n todo-app"
        }
    }
}

stage("Health Check") {
    steps {
        withCredentials([file(credentialsId: 'k8s-kubeconfig', variable: 'KUBECONFIG')]) {
            sh "kubectl rollout status deployment/backend -n todo-app --timeout=120s"
            sh "kubectl rollout status deployment/frontend -n todo-app --timeout=120s"
        }
        sh "curl -f http://172.31.20.188:32641/ -o /dev/null"
    }
}    }

    post {
    success {
        echo "Deployment successful — Build: ${IMAGE_TAG}"
    }
    failure {
        echo "Deployment failed — rolling back"
        withCredentials([file(credentialsId: 'k8s-kubeconfig', variable: 'KUBECONFIG')]) {
            sh "kubectl rollout undo deployment/backend -n todo-app || true"
            sh "kubectl rollout undo deployment/frontend -n todo-app || true"
        }
    }
    always {
        sh "docker logout || true"
    }
}
}