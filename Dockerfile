FROM node:20-slim

# Set up npm to authenticate with GitHub Package Registry
ARG GITHUB_TOKEN
RUN echo "//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}" > ~/.npmrc && \
    echo "@gitmpr:registry=https://npm.pkg.github.com" >> ~/.npmrc

# Install the package from GitHub Package Registry
RUN npm install -g @gitmpr/hello-world-npm

# Clean up npmrc to remove token from final image
RUN rm ~/.npmrc

# Run the hello-world command
CMD ["hello-world"]
