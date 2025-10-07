FROM node:20-slim

# Install the package from GitHub Package Registry using secret mount
RUN --mount=type=secret,id=github_token \
    echo "//npm.pkg.github.com/:_authToken=$(cat /run/secrets/github_token)" > ~/.npmrc && \
    echo "@gitmpr:registry=https://npm.pkg.github.com" >> ~/.npmrc && \
    npm install -g @gitmpr/hello-world-npm && \
    rm ~/.npmrc

# Run the hello-world command
CMD ["hello-world"]
